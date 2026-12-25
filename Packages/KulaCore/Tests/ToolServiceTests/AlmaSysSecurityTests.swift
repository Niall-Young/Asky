import Contracts
import Foundation
import LocalStore
import Testing
import os
@testable import ToolService

private final class BlockingWriteAdapter: ToolAdapter, @unchecked Sendable {
    let definition: ToolDefinition
    let runs = OSAllocatedUnfairLock(initialState: 0)

    init(_ name: String, writeKind: WriteKind = .modify, rule: ConfirmationRule = .always, source: DataSourceID = .calendar) {
        definition = ToolDefinition(
            name: name,
            summary: name,
            source: source,
            effect: .write,
            writeKind: writeKind,
            confirmation: rule,
            externallyExposable: true,
            agentExposable: true
        )
    }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        ConfirmationPreview(target: definition.name, changes: ["edit"])
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        runs.withLock { $0 += 1 }
        return AdapterOutput(output: ["ok": true])
    }
}

@Suite("AlmaSysSecurity")
struct AlmaSysSecurityTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "alma-sys-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. CLI Environment Sanitization & Read-Only Fast-Pass

    @Test func authorizedCLIDecodesLegacyAndSanitizesEnvironment() throws {
        let legacyJSON = #"{"command":"git","policy":"confirm","enabled":true}"#
        let decoded = try JSONDecoder().decode(AuthorizedCLI.self, from: Data(legacyJSON.utf8))
        #expect(decoded.command == "git")
        #expect(decoded.allowedEnvKeys.isEmpty)
        #expect(decoded.readOnlyArgumentPrefixes.isEmpty)

        let sourceEnv: [String: String] = [
            "HOME": "/Users/dev",
            "USER": "dev",
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "HTTP_PROXY": "http://127.0.0.1:7890",
            "XDG_CONFIG_HOME": "/Users/dev/.config",
            "EXTRA_SAFE_VAR": "ok",
            "ASKY_MCP_CREDENTIAL": "secret-cred",
            "KULAHERE_API_KEY": "secret-kula",
            "DYLD_INSERT_LIBRARIES": "/tmp/inject.dylib",
            "OPENAI_API_KEY": "sk-1234",
            "GITHUB_TOKEN": "ghp_1234",
            "APP_SECRET": "top-secret",
        ]
        let sanitized = CLIAdapter.environment(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            allowedEnvKeys: ["EXTRA_SAFE_VAR", "ASKY_MCP_CREDENTIAL", "OPENAI_API_KEY", "GITHUB_TOKEN"],
            source: sourceEnv
        )
        #expect(sanitized["HOME"] == "/Users/dev")
        #expect(sanitized["HTTP_PROXY"] == "http://127.0.0.1:7890")
        #expect(sanitized["XDG_CONFIG_HOME"] == "/Users/dev/.config")
        #expect(sanitized["EXTRA_SAFE_VAR"] == "ok")
        #expect(sanitized["NO_COLOR"] == "1")
        #expect(sanitized["TERM"] == "dumb")
        #expect(sanitized["ASKY_MCP_CREDENTIAL"] == nil)
        #expect(sanitized["KULAHERE_API_KEY"] == nil)
        #expect(sanitized["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(sanitized["OPENAI_API_KEY"] == nil)
        #expect(sanitized["GITHUB_TOKEN"] == nil)
        #expect(sanitized["APP_SECRET"] == nil)
    }

    @Test func cliReadOnlyFastPassAllowsSafeSubcommandsAndGatesWrites() async throws {
        // Pure unit verification of fast-pass classifier
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["--help"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["-h"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["--version"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["-V"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["status"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["log", "-n", "5"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["diff", "HEAD~1"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["show", "HEAD"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "gh", arguments: ["pr", "view", "42"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "gh", arguments: ["pr", "list"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "gh", arguments: ["issue", "view", "7"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "gh", arguments: ["issue", "list"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "orca", arguments: ["list"]))
        #expect(CLIReadOnlyArguments.isReadOnly(command: "orca", arguments: ["status"]))

        // Writes, unknown subcommands, and side-effect flags must NOT bypass confirmation
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["commit", "-m", "msg"]))
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["push"]))
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["diff", "--output=/tmp/x"]))
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "git", arguments: ["-c", "core.pager=evil", "status"]))
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "gh", arguments: ["pr", "merge", "42"]))
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "gh", arguments: ["pr", "view", "42", "--web"]))
        #expect(!CLIReadOnlyArguments.isReadOnly(command: "echo", arguments: ["hi"]))

        // End-to-end through ToolService under .confirm policy:
        // `git --version` bypasses presenter; `git commit` prompts with argumentsDigest.
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let prompted = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let service = ToolService(
            store: try LocalStore(inMemoryWithRoot: dir),
            policy: { PolicySnapshot(enabledSources: []) },
            presenter: { req in
                prompted.withLock { $0.append(req) }
                return .rejected
            }
        )
        await service.capabilities.update(.init(clis: [.init(command: "git", policy: .confirm)]))
        let agent = CallerOrigin.agent(sessionID: "cli-fastpass")

        let versionResult = await service.submit(ActionRequest(
            tool: "cli_git",
            arguments: ["args": ["--version"]],
            origin: agent,
            intent: .explicitRequest
        ))
        #expect(versionResult.status == .completed)
        #expect(versionResult.output?["stdout"]?.stringValue?.lowercased().contains("git version") == true)
        #expect(prompted.withLock { $0.isEmpty })

        let writeReq = ActionRequest(
            tool: "cli_git",
            arguments: ["args": ["commit", "-m", "test"]],
            origin: agent,
            intent: .explicitRequest
        )
        let writeResult = await service.submit(writeReq)
        #expect(writeResult.status == .rejected)
        #expect(prompted.withLock { $0.count } == 1)
        #expect(prompted.withLock { $0.first?.argumentsDigest } == writeReq.argumentsDigest)
    }

    // MARK: - 2. External MCP Prompt-Cache Stability, Monotonic Order & Direct Activation

    @Test func externalMCPGuidanceStaysStableAcrossConnectionStateFlaps() throws {
        let server = ExternalMCPServerConfig(id: "srv-1", name: "GitHub", enabled: true, kind: .remote, url: "https://example.com/mcp")
        let disabled = ExternalMCPServerConfig(id: "srv-2", name: "Disabled", enabled: false, kind: .local, command: "echo")
        let entries: [JSONValue] = (0..<30).map { ["name": .string("tool_\($0)")] }
        let tools = try ExternalMCPManager.tools(entries, server: server, secrets: .init())

        var catalog = ExternalMCPToolCatalog(directExposureLimit: 24)
        catalog.install(tools, server: server)

        var snapshot = ExternalMCPSnapshot()
        snapshot.servers = [server, disabled]
        snapshot.statuses[server.id] = .connected(tools: tools, connectedAt: Date())
        let whenConnected = catalog.guidance(snapshot)

        snapshot.statuses[server.id] = .disconnected
        let whenDisconnected = catalog.guidance(snapshot)

        snapshot.statuses[server.id] = .connecting
        let whenConnecting = catalog.guidance(snapshot)

        snapshot.statuses[server.id] = .failed("transient timeout")
        let whenFailed = catalog.guidance(snapshot)

        #expect(whenConnected == whenDisconnected)
        #expect(whenConnected == whenConnecting)
        #expect(whenConnected == whenFailed)
        #expect(whenConnected.joined().contains("GitHub"))
        #expect(!whenConnected.joined().contains("Disabled"))
    }

    @Test func externalMCPActivationIsMonotonicAndSupportsDirectActivation() throws {
        let server = ExternalMCPServerConfig(id: "srv-m", name: "Mono", enabled: true, kind: .local)
        let entries: [JSONValue] = (0..<30).map { ["name": .string("op_\($0)")] }
        let tools = try ExternalMCPManager.tools(entries, server: server, secrets: .init())

        var catalog = ExternalMCPToolCatalog(directExposureLimit: 24)
        catalog.install(tools, server: server)

        _ = try catalog.search(["query": "op_1"], servers: [server])
        _ = try catalog.search(["query": "op_2"], servers: [server])
        let orderBeforeResearch = catalog.definitions.map(\.name)
        let idx1 = try #require(orderBeforeResearch.firstIndex(of: "mcp_Mono__op_1"))
        let idx2 = try #require(orderBeforeResearch.firstIndex(of: "mcp_Mono__op_2"))
        #expect(idx1 < idx2)

        // Searching an already-active tool must NOT reorder the active prefix.
        _ = try catalog.search(["query": "op_1"], servers: [server])
        #expect(catalog.definitions.map(\.name) == orderBeforeResearch)

        // Direct call activation appends a never-searched enabled tool at the tail.
        let activated = catalog.activateToolIfEnabled("mcp_Mono__op_29")
        #expect(activated?.name == "mcp_Mono__op_29")
        #expect(catalog.definitions.last?.name == "mcp_Mono__op_29")
        #expect(catalog.activateToolIfEnabled("mcp_Mono__does_not_exist") == nil)
    }

    // MARK: - 3. ToolService.authorize Timeout & SystemPermissions.pending Cleanup

    @Test func authorizeTimeoutCleansUpSystemPermissionsPendingAndReturnsTimeoutError() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let hungTask = await MainActor.run { () -> Task<PermissionState, Error> in
            let task = Task<PermissionState, Error> {
                try await Task.sleep(for: .seconds(60))
                return .authorized
            }
            SystemPermissions.registerPendingTask(task, for: .calendar)
            return task
        }
        defer { hungTask.cancel() }

        let service = ToolService(
            store: try LocalStore(inMemoryWithRoot: dir),
            policy: { PolicySnapshot(enabledSources: [.calendar]) },
            presenter: { _ in .approved },
            authorizeTimeout: .milliseconds(120),
            authorize: { _, _ in
                try await Task.sleep(for: .seconds(30))
            }
        )
        await service.register(BlockingWriteAdapter("cal_edit", writeKind: .modify, source: .calendar))

        let start = ContinuousClock.now
        let result = await service.submit(ActionRequest(
            tool: "cal_edit",
            arguments: [:],
            origin: .agent(sessionID: "s-timeout"),
            intent: .explicitRequest
        ))
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(result.status == .failed)
        #expect(result.error?.code == .timeout)
        let stillPending = await MainActor.run { SystemPermissions.hasPendingRequest(.calendar) }
        #expect(!stillPending)
    }

    // MARK: - 4. Four-State ConfirmationDecision, Session Cache & Parallel Auto-Release

    @Test func confirmationDecisionCodableAndBackwardCompatibility() throws {
        let decisions: [ConfirmationDecision] = [
            .approved,
            .approvedForSession,
            .rejected,
            .rejectedWithReason("改到周五下午"),
        ]
        for decision in decisions {
            let encoded = try JSONEncoder().encode(decision)
            let decoded = try JSONDecoder().decode(ConfirmationDecision.self, from: encoded)
            #expect(decoded == decision)
        }
        #expect(try JSONDecoder().decode(ConfirmationDecision.self, from: Data(#""approved""#.utf8)) == .approved)
        #expect(try JSONDecoder().decode(ConfirmationDecision.self, from: Data(#""rejected""#.utf8)) == .rejected)
        #expect(ConfirmationDecision.approved.rawValue == "approved")
        #expect(ConfirmationDecision.rejected.rawValue == "rejected")
    }

    @Test func sessionApprovalCachesNonDeleteToolsReleasesParallelWaitersAndNeverCachesDelete() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let promptCount = OSAllocatedUnfairLock(initialState: 0)
        let (firstAskedStream, firstAsked) = AsyncStream<Void>.makeStream()
        let (secondAskedStream, secondAsked) = AsyncStream<Void>.makeStream()
        let (releaseFirstStream, releaseFirst) = AsyncStream<Void>.makeStream()

        let service = ToolService(
            store: try LocalStore(inMemoryWithRoot: dir),
            policy: { PolicySnapshot(enabledSources: [.calendar]) },
            presenter: { request in
                let index = promptCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if request.tool == "safe_modify" {
                    if index == 1 {
                        firstAsked.yield(())
                        for await _ in releaseFirstStream { break }
                        return .approvedForSession
                    } else if index == 2 {
                        secondAsked.yield(())
                        try? await Task.sleep(for: .seconds(10))
                        return .rejected
                    }
                    return .rejected
                }
                if request.tool == "danger_delete" {
                    return .approvedForSession
                }
                return .rejectedWithReason("请改为周五 15:00")
            }
        )

        let modify = BlockingWriteAdapter("safe_modify", writeKind: .modify, rule: .always)
        let delete = BlockingWriteAdapter("danger_delete", writeKind: .delete, rule: .always)
        let rejectable = BlockingWriteAdapter("reason_modify", writeKind: .modify, rule: .always)
        await service.register(modify)
        await service.register(delete)
        await service.register(rejectable)

        let sessionA = CallerOrigin.agent(sessionID: "session-A")
        let sessionB = CallerOrigin.agent(sessionID: "session-B")

        // Launch two concurrent calls for the same (sessionID, toolName).
        let call1 = Task {
            await service.submit(ActionRequest(tool: "safe_modify", arguments: ["n": 1], origin: sessionA, intent: .explicitRequest))
        }
        for await _ in firstAskedStream { break }
        let call2 = Task {
            await service.submit(ActionRequest(tool: "safe_modify", arguments: ["n": 2], origin: sessionA, intent: .explicitRequest))
        }
        for await _ in secondAskedStream { break }

        // Approving call1 for the session must immediately release pending call2 as well.
        releaseFirst.yield(())
        releaseFirst.finish()
        let r1 = await call1.value
        let r2 = await call2.value
        #expect(r1.status == .completed)
        #expect(r2.status == .completed)
        #expect(await service.hasSessionApproval(sessionID: "session-A", toolName: "safe_modify"))

        // Third call in same session skips presenter completely.
        let countBeforeThird = promptCount.withLock { $0 }
        let r3 = await service.submit(ActionRequest(tool: "safe_modify", arguments: ["n": 3], origin: sessionA, intent: .explicitRequest))
        #expect(r3.status == .completed)
        #expect(promptCount.withLock { $0 } == countBeforeThird)

        // Different session does NOT inherit session-A approval.
        let rOther = await service.submit(ActionRequest(tool: "safe_modify", arguments: ["n": 4], origin: sessionB, intent: .explicitRequest))
        #expect(rOther.status == .rejected)

        // Delete tools MUST NEVER be cached even if presenter returns .approvedForSession.
        let del1 = await service.submit(ActionRequest(tool: "danger_delete", arguments: ["id": "1"], origin: sessionA, intent: .explicitRequest))
        #expect(del1.status == .completed)
        #expect(!(await service.hasSessionApproval(sessionID: "session-A", toolName: "danger_delete")))
        let beforeSecondDel = promptCount.withLock { $0 }
        let del2 = await service.submit(ActionRequest(tool: "danger_delete", arguments: ["id": "2"], origin: sessionA, intent: .explicitRequest))
        #expect(del2.status == .completed)
        #expect(promptCount.withLock { $0 } == beforeSecondDel + 1)

        // .rejectedWithReason propagates user's redirection reason in ToolError.message.
        let rejected = await service.submit(ActionRequest(tool: "reason_modify", arguments: [:], origin: sessionA, intent: .explicitRequest))
        #expect(rejected.status == .rejected)
        #expect(rejected.error?.code == .userRejected)
        #expect(rejected.error?.message.contains("请改为周五 15:00") == true)
    }

    // MARK: - 5. ForbiddenAutomationTargets & HapticFeedback

    @Test func forbiddenAutomationTargetsBlocks30PlusHighRiskBundlesCaseInsensitively() {
        #expect(ForbiddenAutomationTargets.bundleIdentifiers.count >= 30)
        let mustBlock = [
            "com.apple.systempreferences",
            "COM.APPLE.SYSTEMSETTINGS",
            "com.apple.tccd",
            "com.apple.tcc.AuthorizationPromptService",
            "com.apple.SecurityAgent",
            "com.apple.Passwords",
            "com.apple.keychainaccess",
            "com.1password.1password",
            "com.bitwarden.desktop",
            "org.keepassxc.keepassxc",
            "com.dashlane.Dashlane",
            "in.sinew.Enpass-Desktop",
            "com.apple.WindowServer",
            "com.apple.dock",
        ]
        for bundle in mustBlock {
            #expect(ForbiddenAutomationTargets.isForbidden(bundleIdentifier: bundle), "Must block \(bundle)")
            #expect(throws: ToolError.self) {
                try ForbiddenAutomationTargets.validate(bundleIdentifier: bundle)
            }
        }
        let allowed = ["com.apple.Safari", "com.apple.finder", "com.apple.TextEdit", "com.example.MySettingsViewer", nil]
        for bundle in allowed {
            #expect(!ForbiddenAutomationTargets.isForbidden(bundleIdentifier: bundle))
        }
    }

    @Test func hapticFeedbackSequenceParsingClampsDelaysAndSteps() {
        let steps = HapticFeedback.parseSequence("weak, 30, strong, 9999, medium, -20, alignment")
        #expect(steps == [
            .pulse(.weak),
            .delayMilliseconds(30),
            .pulse(.strong),
            .delayMilliseconds(HapticFeedback.maxStepDelayMilliseconds),
            .pulse(.medium),
            .pulse(.alignment),
        ])

        let huge = Array(repeating: "weak", count: 64).joined(separator: ",")
        #expect(HapticFeedback.parseSequence(huge).count == HapticFeedback.maxSequenceSteps)

        let previous = HapticFeedback.isEnabled
        HapticFeedback.isEnabled = false
        defer { HapticFeedback.isEnabled = previous }
        HapticFeedback.perform(.weak)
        HapticFeedback.performSequence("weak,20,strong")
    }
}

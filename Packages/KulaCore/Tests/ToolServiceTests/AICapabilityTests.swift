import Foundation
import Testing
import Contracts
import LocalStore
@testable import ToolService

@Suite struct AICapabilityTests {
    private func makeSkill(_ root: URL, folder: String, body: String, extra: [String: String] = [:]) throws {
        let directory = root.appending(path: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: directory.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        for (path, content) in extra {
            let file = directory.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private func makeService(_ root: URL) throws -> ToolService {
        ToolService(store: try LocalStore(root: root.appending(path: "store")),
                    policy: { PolicySnapshot(enabledSources: []) }, presenter: { _ in .rejected })
    }

    @Test func frontMatterReadsQuotedAndFoldedValues() {
        let meta = AICapabilityManager.frontMatter("""
        ---
        name: "lark"
        description: >
          Manage Lark docs
          and calendars.
        other: x
        ---
        # Body
        """)
        #expect(meta["name"] == "lark")
        #expect(meta["description"] == "Manage Lark docs and calendars.")
        #expect(meta["other"] == "x")
        #expect(AICapabilityManager.frontMatter("no header").isEmpty)
    }

    @Test func scansDirectoriesDedupesAndHonorsDisabledSkills() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-skills-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "a"), second = root.appending(path: "b")
        try makeSkill(first, folder: "lark", body: "---\nname: lark\ndescription: \(String(repeating: "长", count: 300))\n---\n")
        try makeSkill(first, folder: "orca-cli", body: "---\ndescription: Orca worktrees\n---\n")
        try makeSkill(second, folder: "lark", body: "---\nname: lark\ndescription: duplicate\n---\n")
        try FileManager.default.createDirectory(at: second.appending(path: "not-a-skill"), withIntermediateDirectories: true)
        let skills = AICapabilityManager.scanSkills(.init(skillDirectories: [first.path, second.path, "/missing"],
                                                          disabledSkills: ["orca-cli"]))
        #expect(skills.map(\.name) == ["lark", "orca-cli"])
        #expect(skills[0].summary.count == AICapabilityManager.maxSummaryCharacters)
        #expect(skills[0].enabled && !skills[1].enabled)
        #expect(skills[1].summary == "Orca worktrees")
    }

    @Test func skillReadIsConfinedToTheSkillDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-skills-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = root.appending(path: "skills")
        try makeSkill(skills, folder: "demo", body: "---\nname: demo\ndescription: Demo\n---\nUse demo-cli.",
                      extra: ["references/api.md": "API"])
        try "secret".write(to: root.appending(path: "secret.txt"), atomically: true, encoding: .utf8)
        let service = try makeService(root)
        await service.capabilities.update(.init(skillDirectories: [skills.path]))
        let agent = CallerOrigin.agent(sessionID: "s")

        let main = await service.submit(ActionRequest(tool: "skill_read", arguments: ["name": "demo"], origin: agent, intent: .explicitRequest))
        #expect(main.status == .completed)
        #expect(main.output?["content"]?.stringValue?.contains("Use demo-cli.") == true)
        #expect(main.output?["files"]?.arrayValue == ["references/api.md"])

        let reference = await service.submit(ActionRequest(tool: "skill_read", arguments: ["name": "demo", "file": "references/api.md"],
                                                           origin: agent, intent: .explicitRequest))
        #expect(reference.output?["content"] == "API")

        let escape = await service.submit(ActionRequest(tool: "skill_read", arguments: ["name": "demo", "file": "../../secret.txt"],
                                                        origin: agent, intent: .explicitRequest))
        #expect(escape.status == .failed)

        let guidance = await service.capabilities.guidance().joined()
        #expect(guidance.contains("- demo：Demo") && guidance.contains("skill_read"))
    }

    @Test func defaultSkillFileCannotLinkOutsideSkillDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = root.appending(path: "skills")
        let directory = skills.appending(path: "demo")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appending(path: "SKILL.md")
        let secret = root.appending(path: "secret")
        try "secret".write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        let service = try makeService(root)
        await service.capabilities.update(.init(skillDirectories: [skills.path]))
        #expect(await service.capabilities.skills().isEmpty)
        await #expect(throws: ToolError.self) { try await service.capabilities.readSkill(name: "demo", file: nil) }
        try FileManager.default.removeItem(at: link)
        let local = directory.appending(path: "guide.md")
        try "local".write(to: local, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: local)
        let value = try await service.capabilities.readSkill(name: "demo", file: nil)
        #expect(value["content"] == "local")
    }

    @Test func extremeCLITimeoutsAreBounded() throws {
        let definition = AICapabilityManager.cliDefinition("cli_echo", .init(command: "echo", policy: .confirm))
        let adapter = CLIAdapter(definition: definition, command: "echo")
        for n in [1e30, -1e30, Double.nan, .infinity, -.infinity] {
            let call = try adapter.invocation(["args": [], "timeoutSeconds": .number(n)])
            #expect(call.timeout == (n.isFinite ? (n > 0 ? AICapabilityManager.maxTimeout : 1) : AICapabilityManager.defaultTimeout))
        }
    }

    @Test func cancelTerminalRequestsIncludesDynamicallyResolvedCLI() async throws {
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let (prompt, prompts) = AsyncStream<Void>.makeStream()
        let (resume, decisions) = AsyncStream<Void>.makeStream()
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: []) }, presenter: { _ in
            prompts.yield(())
            for await _ in resume { break }
            return .approved
        })
        await service.capabilities.update(.init(skillDirectories: [], clis: [.init(command: "echo", policy: .confirm)]))
        let pending = Task {
            defer { prompts.finish() }
            return await service.submit(req("cli_echo", ["args": ["hello"]], origin: .agent(sessionID: "s")))
        }
        for await _ in prompt { break }
        await service.cancelRequests(for: .terminal)
        decisions.finish()
        let result = await pending.value
        #expect(result.status == .cancelled)
        #expect(result.output == nil)
    }

    @Test func externalCLIsRequireWriteAccessAndApproval() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try makeService(root)
        let def = AICapabilityManager.cliDefinition("cli_echo", .init(command: "echo", policy: .direct))
        let instance = MCPInstance(name: "test", enabled: true, readOnly: true, sources: [def.source])
        var policy = PolicySnapshot(enabledSources: [def.source], mcpInstances: [instance.id: instance])
        let origin = CallerOrigin.mcp(instanceID: instance.id)
        #expect(service.exposureError(def, origin: origin, policy: policy)?.code == .permissionDenied)
        policy.mcpInstances[instance.id]?.readOnly = false
        #expect(service.exposureError(def, origin: origin, policy: policy) == nil)
        #expect(service.needsConfirmation(def, ActionRequest(tool: def.name, arguments: [:], origin: origin, intent: .explicitRequest)))
    }

    @Test func directCLIFromWritableMCPStillReachesPresenter() async throws {
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let instance = MCPInstance(name: "test", enabled: true, readOnly: false, sources: [.terminal])
        let service = ToolService(store: store, policy: {
            PolicySnapshot(enabledSources: [.terminal], mcpInstances: [instance.id: instance])
        }, presenter: { _ in .rejected })
        await service.capabilities.update(.init(skillDirectories: [], clis: [.init(command: "echo", policy: .direct)]))
        let result = await service.submit(ActionRequest(tool: "cli_echo", arguments: ["args": ["test"]],
            origin: .mcp(instanceID: instance.id), intent: .explicitRequest))
        #expect(result.error?.code == .userRejected)
    }

    @Test func cliDefinitionsFollowTheApprovalPolicy() {
        let confirm = AICapabilityManager.cliDefinition("cli_lark_cli", .init(command: "lark-cli", policy: .confirm))
        #expect(confirm.effect == .write && confirm.confirmation == .always && confirm.externallyExposable)
        let explicit = AICapabilityManager.cliDefinition("cli_x", .init(command: "x", policy: .explicitDirect))
        #expect(explicit.confirmation == .explicitDirectOtherwiseConfirm)
        let direct = AICapabilityManager.cliDefinition("cli_x", .init(command: "x", policy: .direct))
        #expect(direct.effect == .read && direct.confirmation == .never && direct.externallyExposable)
        #expect(AICapabilityManager.toolName(for: "lark-cli") == "cli_lark_cli")
        #expect(!AICapabilityManager.isValidCommandName("rm -rf"))
        #expect(!AICapabilityManager.isValidCommandName("../bin/sh"))
        #expect(AICapabilityManager.isValidCommandName("yt-dlp"))
    }

    @Test func authorizedCLIRunsWithoutAShellAndOnlyForAsky() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-cli-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try makeService(root)
        await service.capabilities.update(.init(skillDirectories: [], clis: [
            .init(command: "echo", policy: .direct), .init(command: "false", policy: .direct)
        ]))
        let agent = CallerOrigin.agent(sessionID: "s")
        let names = await service.definitions(for: agent).map(\.name)
        #expect(names.contains("cli_echo") && !names.contains("skill_read"))

        let echoed = await service.submit(ActionRequest(tool: "cli_echo", arguments: ["args": ["hi", "$HOME", "a;b"]],
                                                        origin: agent, intent: .explicitRequest))
        #expect(echoed.status == .completed)
        #expect(echoed.output?["stdout"] == "hi $HOME a;b\n")

        let failed = await service.submit(ActionRequest(tool: "cli_false", arguments: ["args": []], origin: agent, intent: .explicitRequest))
        #expect(failed.status == .failed)

        let launcher = await service.submit(ActionRequest(tool: "cli_echo", arguments: ["args": ["x"]], origin: .launcher, intent: .explicitRequest))
        #expect(launcher.status != .completed)
        #expect(await service.definitions(for: .launcher).allSatisfy { !AICapabilityManager.owns($0.name) })
        #expect(await service.definitions(for: .mcp(instanceID: "any")).allSatisfy { !AICapabilityManager.owns($0.name) })
    }

    @Test func confirmPolicyAsksBeforeRunning() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-cli-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try makeService(root)
        await service.capabilities.update(.init(skillDirectories: [], clis: [.init(command: "echo", policy: .confirm)]))
        let result = await service.submit(ActionRequest(tool: "cli_echo", arguments: ["args": ["hi"]],
                                                        origin: .agent(sessionID: "s"), intent: .explicitRequest))
        #expect(result.status == .rejected)
        #expect(result.output == nil)
    }
}

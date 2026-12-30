import Foundation
import Testing
import Contracts
import LocalStore
import os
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

    @Test func legacyCapabilitiesIgnoreOldCommandGrantsWithoutResettingSkills() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let manager = AICapabilityManager(store: store)
        let legacy = #"{"skillDirectories":["~/Skills"],"disabledSkills":["old"],"clis":[{"command":"echo","policy":"direct"},{"policy":"unknown"}]}"#
        store.setSetting(AICapabilityManager.settingsKey, legacy)
        manager.seedDefaultsIfNeeded()
        let saved = await manager.settings()
        #expect(saved == AICapabilitySettings(skillDirectories: ["~/Skills"], disabledSkills: ["old"]))
        #expect(!AICapabilityManager.owns("cli_echo"))
        #expect(await manager.guidance().allSatisfy { !$0.contains("cli_echo") })
        await manager.update(saved)
        #expect(store.setting(AICapabilityManager.settingsKey)?.contains("clis") == false)
    }

    @Test func loginPathReadsInteractiveStartupAndResolvesExecutableSymlinks() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appending(path: "custom bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appending(path: "demo-cli"), withDestinationURL: URL(filePath: "/bin/echo"))
        try "echo banner; echo warning >&2; export PATH=\"\(bin.path):.:relative::/usr/bin:/bin\"".write(
            to: root.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let env = ["HOME": root.path, "ZDOTDIR": root.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let paths = await LocalAIProcess.probeLoginPath(shell: "/bin/zsh", environment: env)
        #expect(paths == [bin.path, "/usr/bin", "/bin"])
        #expect(AICapabilityManager.resolve("demo-cli", in: paths)?.lastPathComponent == "demo-cli")
        #expect(AICapabilityManager.resolve("../bin/sh", in: paths) == nil)
        #expect(await LocalAIProcess.probeLoginPath(shell: "/nonexistent", environment: env).isEmpty)
        await LocalAIProcess.loadLoginPath.value
        let merged = LocalAIProcess.searchPath
        #expect(Set(merged).count == merged.count)
        #expect(merged.contains(FileManager.default.homeDirectoryForCurrentUser.path + "/go/bin"))
        #expect(merged.contains("/opt/homebrew/bin"))
    }

    @Test func loginPathTimesOutAndDiscardsPartialOutput() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "/bin/sleep 20".write(to: root.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let start = ContinuousClock.now
        let paths = await LocalAIProcess.probeLoginPath(shell: "/bin/zsh", environment: ["ZDOTDIR": root.path, "HOME": root.path])
        #expect(paths.isEmpty)
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test func loginPathAllowsSlowStartupWithinExtendedBudget() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "/bin/sleep 2; export PATH=\"/delayed/bin:/usr/bin:/bin\"".write(
            to: root.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let env = ["HOME": root.path, "ZDOTDIR": root.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let start = ContinuousClock.now
        let paths = await LocalAIProcess.probeLoginPath(shell: "/bin/zsh", environment: env)
        let elapsed = start.duration(to: .now)
        #expect(paths.first == "/delayed/bin")
        #expect(paths.contains("/usr/bin"))
        #expect(elapsed >= .seconds(2) && elapsed < .seconds(5))
    }

    @Test func explicitProcessEnvironmentPathOverridesComputedSearchPath() throws {
        let process = try LocalAIProcess(URL(filePath: "/bin/sh"), timeout: 5,
                                         cancelled: OSAllocatedUnfairLock(initialState: false))
        defer { process.cleanup() }
        let output = try process.capture(["-c", #"printf '%s' "$PATH""#],
                                         environment: ["PATH": "/explicit/bin:/usr/bin"])
        #expect(String(decoding: output, as: UTF8.self) == "/explicit/bin:/usr/bin")
    }

    @Test func concurrentLoginPathWaitersShareOneDeduplicatedSearchPath() async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { await LocalAIProcess.loadLoginPath.value } }
        }
        let merged = LocalAIProcess.searchPath
        #expect(Set(merged).count == merged.count)
        #expect(merged.allSatisfy { $0.hasPrefix("/") })
        #expect(merged.contains("/opt/homebrew/bin"))
    }

    @Test func skillRunUsesEnabledNamesAndSkillRelativeScripts() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = root.appending(path: "skills")
        let folder = skills.appending(path: "demo")
        let path = "scripts/status"
        try makeSkill(skills, folder: "demo", body: "Check status.",
                      extra: [path: "#!/bin/sh\ncat ./status.txt\n", "status.txt": "ready"])
        try makeSkill(skills, folder: "off", body: "Disabled.")
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: path).path)
        try fm.createSymbolicLink(at: folder.appending(path: "scripts/outside"), withDestinationURL: URL(fileURLWithPath: "/bin/echo"))
        let service = ToolService(store: try LocalStore(inMemoryWithRoot: root), policy: {
            PolicySnapshot(enabledSources: [.terminal, .plugins], approvalMode: .fullAccess)
        }, presenter: { _ in .rejected })
        await service.capabilities.update(.init(skillDirectories: [skills.path], disabledSkills: ["off"]))
        let definitions = await service.capabilities.definitions()
        #expect(definitions.map(\.name) == ["skill_read", "skill_run"])
        for definition in definitions {
            #expect(definition.inputSchema["properties"]?["name"]?["enum"] == ["demo"])
        }
        let guidance = await service.capabilities.guidance().joined()
        #expect(guidance.contains("SKILL.md") && guidance.contains("skill_run") && guidance.contains("scripts/"))
        let agent = CallerOrigin.agent(sessionID: "test")
        let commands: [(String, [JSONValue])] = [("sh", [.string(path)]), (path, []), ("./" + path, [])]
        for (command, args) in commands {
            let result = await service.submit(req("skill_run", ["name": "demo", "command": .string(command),
                                                               "args": .array(args), "cwd": "."], origin: agent))
            #expect(result.output?["stdout"] == "ready")
        }
        for command in ["../bin/sh", "/bin/sh", "scripts/outside", "./status.txt", "sh scripts/status"] {
            let result = await service.submit(req("skill_run", ["name": "demo", "command": .string(command), "args": .array([])], origin: agent))
            #expect(result.error?.code == .unavailable)
        }
        let disabled = await service.submit(req("skill_run", ["name": "off", "command": "echo", "args": .array([])], origin: agent))
        #expect(disabled.error?.code == .targetNotFound)
    }

    @Test func cancellingTerminalApprovalStopsSkillCommand() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try makeSkill(root, folder: "demo", body: "Use echo.")
        let (prompt, prompts) = AsyncStream<Void>.makeStream()
        let (resume, decisions) = AsyncStream<Void>.makeStream()
        let service = ToolService(store: try LocalStore(inMemoryWithRoot: root),
                                  policy: { PolicySnapshot(enabledSources: []) }, presenter: { _ in
            prompts.yield(())
            for await _ in resume { break }
            return .approved
        })
        await service.capabilities.update(.init(skillDirectories: [root.path]))
        let pending = Task {
            defer { prompts.finish() }
            return await service.submit(req("skill_run", ["name": "demo", "command": "echo", "args": ["hello"]],
                                            origin: .agent(sessionID: "s")))
        }
        for await _ in prompt { break }
        await service.cancelRequests(for: .terminal)
        decisions.finish()
        let result = await pending.value
        #expect(result.status == .cancelled)
        #expect(result.output == nil)
    }

    @Test func skillCommandRequiresEnabledSkillAndApprovalAndNeverExposesToMCP() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try makeSkill(root, folder: "demo", body: "Use echo.")
        let store = try LocalStore(inMemoryWithRoot: root)
        let instance = MCPInstance(name: "test", enabled: true, readOnly: false, sources: [.terminal, .plugins])
        let service = ToolService(store: store, policy: {
            PolicySnapshot(enabledSources: [.terminal, .plugins], mcpInstances: [instance.id: instance])
        }, presenter: { _ in .rejected })
        let agent = CallerOrigin.agent(sessionID: "s")
        let args: JSONValue = ["name": "demo", "command": "echo", "args": ["hi", "$HOME", "a;b"]]
        let request = ActionRequest(tool: "skill_run", arguments: args, origin: agent, intent: .explicitRequest)
        #expect(await service.submit(request).status == .failed)
        await service.capabilities.update(.init(skillDirectories: [root.path]))
        #expect(await service.definitions(for: agent).map(\.name).contains("skill_run"))
        for origin in [CallerOrigin.launcher, .mcp(instanceID: instance.id)] {
            #expect(await service.definitions(for: origin).allSatisfy { $0.name != "skill_run" })
            #expect(await service.capabilities.adapter(named: "skill_run", origin: origin) == nil)
        }
        let denied = await service.submit(req("skill_run", args, origin: agent))
        #expect(denied.error?.code == .userRejected)
        let single = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.terminal]) },
                                 presenter: { _ in .approvedForSession })
        #expect(await single.submit(req("skill_run", args, origin: agent)).status == .completed)
        #expect(await single.hasSessionApproval(sessionID: "s", toolName: "skill_run") == false)
        let allowed = ToolService(store: store, policy: {
            PolicySnapshot(enabledSources: [.terminal], approvalMode: .fullAccess)
        }, presenter: { _ in .rejected })
        let result = await allowed.submit(req("skill_run", args, origin: agent))
        #expect(result.output?["stdout"] == "hi $HOME a;b\n")
        await allowed.capabilities.update(.init(skillDirectories: [root.path], disabledSkills: ["demo"]))
        #expect(await allowed.definitions(for: agent).allSatisfy { $0.name != "skill_run" })
    }
}

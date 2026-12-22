import Contracts
import DirectActions
import Foundation
import LocalStore
import os
import Testing
import ToolService
@testable import Adapters

@Suite struct AskyMCPToolsTests {
    private func makeFixture() throws -> (LocalStore, AskyBuiltinToolsConfig, OSAllocatedUnfairLock<[Quicklink]>, OSAllocatedUnfairLock<[String]>) {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-mcp-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try LocalStore(inMemoryWithRoot: root)
        let quicklinksBox = OSAllocatedUnfairLock(initialState: [
            Quicklink(name: "GitHub", template: "https://github.com/search?q={query}", keyword: "gh")
        ])
        let openedBox = OSAllocatedUnfairLock(initialState: [String]())
        let config = AskyBuiltinToolsConfig(
            store: store,
            quicklinks: { quicklinksBox.withLock { $0 } },
            saveQuicklink: { ql in
                quicklinksBox.withLock { list in
                    if let idx = list.firstIndex(where: { $0.id == ql.id }) { list[idx] = ql }
                    else { list.append(ql) }
                }
            },
            deleteQuicklink: { id in
                quicklinksBox.withLock { list in
                    let before = list.count
                    list.removeAll { $0.id == id }
                    return list.count < before
                }
            },
            searchApps: { query, _ in
                query.localizedCaseInsensitiveContains("saf")
                    ? [["kind": "app", "id": "/Applications/Safari.app", "title": "Safari", "subtitle": "/Applications/Safari.app"]]
                    : []
            },
            openRoute: { url in
                openedBox.withLock { $0.append(url) }
                return ["opened": true, "url": .string(url)]
            },
            openChat: { prompt, convID, startNew in
                openedBox.withLock { $0.append("chat:\(prompt ?? "")") }
                return ["opened": true, "newConversation": .bool(startNew), "conversationID": .string(convID ?? "")]
            },
            runtimeStatus: { ["appVersion": "2.0.0", "mcpListening": true] },
            pluginsCatalog: { ["plugins": .array([]), "skills": .array([["name": "demo", "enabled": true]]), "clis": .array([])] }
        )
        return (store, config, quicklinksBox, openedBox)
    }

    @Test func notepadCRUDLifecycleWorksThroughAdapters() async throws {
        let (_, config, _, _) = try makeFixture()
        let create = NotepadCreateTool(config)
        let list = NotepadListTool(config)
        let read = NotepadReadTool(config)
        let update = NotepadUpdateTool(config)
        let append = NotepadAppendTool(config)
        let delete = NotepadDeleteTool(config)

        let created = try await create.execute(["content": "# Launch Plan\nItem 1", "pinned": true])
        let id = try #require(created.output["id"]?.stringValue)
        #expect(created.output["pinned"] == true)

        let listed = try await list.execute(["query": "Launch", "pinnedOnly": true])
        #expect(listed.output.arrayValue?.count == 1)

        let appended = try await append.execute(["id": .string(id), "content": "Item 2"])
        #expect(appended.output["content"]?.stringValue?.contains("Item 2") == true)

        let updated = try await update.execute(["id": .string(id), "pinned": false])
        #expect(updated.output["pinned"] == false)

        let fetched = try await read.execute(["id": .string(id)])
        #expect(fetched.output["content"]?.stringValue == "# Launch Plan\nItem 1\n\nItem 2")

        let deleted = try await delete.execute(["id": .string(id)])
        #expect(deleted.output["deleted"] == true)
        let afterDelete = try await list.execute([:])
        #expect(afterDelete.output.arrayValue?.isEmpty == true)
    }

    @Test func quicklinksCRUDAndUnifiedSearchAndOpenWork() async throws {
        let (store, config, _, opened) = try makeFixture()
        _ = try NotepadStore(store).createNote(content: "# Safari Tips\nShortcuts")

        let created = try await QuicklinksCreateTool(config).execute([
            "name": "Asky Docs",
            "template": "https://asky.app/docs/{query}",
            "keyword": "ad",
        ])
        let qlID = try #require(created.output["id"]?.stringValue)
        let updated = try await QuicklinksUpdateTool(config).execute([
            "id": .string(qlID),
            "name": "Asky Handbook",
        ])
        #expect(updated.output["name"] == "Asky Handbook")

        let search = try await AskySearchTool(config).execute(["query": "Safari"])
        let kinds = Set((search.output["results"]?.arrayValue ?? []).compactMap { $0["kind"]?.stringValue })
        #expect(kinds.contains("app"))
        #expect(kinds.contains("notepad"))

        let openResp = try await AskyOpenTool(config).execute(["target": "settings", "tab": "mcp"])
        #expect(openResp.output["url"] == "asky://settings/mcp")
        #expect(opened.withLock { $0.contains("asky://settings/mcp") })

        let deleted = try await QuicklinksDeleteTool(config).execute(["id": .string(qlID)])
        #expect(deleted.output["deleted"] == true)
    }

    @Test func statusHistoryOpenChatAndPluginsCatalogWork() async throws {
        let (store, config, _, opened) = try makeFixture()
        let conversations = ConversationStore(store)
        let convID = try conversations.create(title: "Asky MCP Chat")
        _ = try conversations.append(conversationID: convID, role: "user", text: "Hello Asky MCP")

        let status = try await AskyStatusTool(config).execute([:])
        #expect(status.output["appVersion"] == "2.0.0")
        #expect(status.output["counts"]?["conversations"] == 1)

        let history = try await HistoryListTool(config).execute(["limit": 10])
        #expect(history.output["conversations"]?.arrayValue?.first?["id"] == .string(convID))

        let chat = try await AskyOpenChatTool(config).execute(["prompt": "Summarize today"])
        #expect(chat.output["opened"] == true)
        #expect(opened.withLock { $0.contains("chat:Summarize today") })

        let catalog = try await PluginsListTool(config).execute([:])
        #expect(catalog.output["skills"]?.arrayValue?.first?["name"] == "demo")
    }

    @Test func mcpPerInstanceToggleControlsNewAskyCapabilities() async throws {
        let (store, config, _, _) = try makeFixture()
        let instances = MCPInstanceStore(store)
        let service = ToolService(store: store, policy: {
            PolicySnapshot(enabledSources: Set(DataSourceID.allCases),
                           mcpInstances: Dictionary(uniqueKeysWithValues: instances.all().map { ($0.id, $0) }))
        }, presenter: { _ in .approved })
        for adapter in config.adapters() {
            await service.register(adapter)
        }
        await service.register(HistoryTool(store: store))
        await service.register(HistoryTool(store: store, reading: true))

        var inst = MCPInstance(id: "asky-client", name: "Agent", enabled: true, readOnly: true, sources: [.notepad])
        try instances.save(inst, credentialHash: "hash")

        let onlyNotepad = await service.definitions(for: .mcp(instanceID: inst.id)).map(\.name)
        #expect(onlyNotepad.contains("notepad_list"))
        #expect(onlyNotepad.contains("notepad_read"))
        #expect(!onlyNotepad.contains("notepad_create")) // readOnly = true
        #expect(!onlyNotepad.contains("history_search")) // .conversations off

        inst.readOnly = false
        inst.sources = [.notepad, .conversations, .launcher, .askySettings, .plugins]
        try instances.update(inst)
        let expanded = await service.definitions(for: .mcp(instanceID: inst.id)).map(\.name)
        #expect(expanded.contains("notepad_create"))
        #expect(expanded.contains("history_list"))
        #expect(expanded.contains("history_search"))
        #expect(expanded.contains("history_read"))
        #expect(expanded.contains("asky_open_chat"))
        #expect(expanded.contains("asky_search"))
        #expect(expanded.contains("asky_open"))
        #expect(expanded.contains("asky_status"))
        #expect(expanded.contains("asky_inspect_settings"))
        #expect(expanded.contains("calculator_evaluate"))
        #expect(expanded.contains("plugins_list"))
    }
}

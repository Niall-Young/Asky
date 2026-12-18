import Testing
import Foundation
import os
import Contracts
import DirectActions
import LocalStore
import ToolService
import Adapters

@Suite(.serialized) struct AskyBuiltinToolsTests {
    private func makeHarness(
        enabledSources: Set<DataSourceID> = [
            .chrome, .snippets, .quicklinks, .windowManagement, .systemActions, .askySettings
        ],
        bookmarks: [ChromeBookmark] = [],
        quicklinks: [Quicklink] = [],
        openedURLs: OSAllocatedUnfairLock<[URL]> = .init(initialState: [])
    ) async throws -> (LocalStore, ToolService) {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-builtin-tools-\(UUID().uuidString)")
        let store = try LocalStore(root: root)
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: enabledSources, approvalMode: .autoReview) },
            presenter: { _ in .rejected }
        )
        let config = AskyBuiltinToolsConfig(
            store: store,
            quicklinks: { quicklinks },
            settingsSnapshot: {
                [
                    "shortcuts": ["launcher": "⌥ Space", "agentChat": "⌃⇧ A"],
                    "keywords": ["snippets": "sn", "clipboard": "cb"],
                    "general": ["defaultCurrency": "CNY"],
                ]
            }
        )
        for adapter in config.adapters() {
            if adapter.definition.name == "quicklinks_open" {
                await service.register(QuicklinksOpenTool(config) { url, _ in
                    openedURLs.withLock { $0.append(url) }
                    return true
                })
            } else {
                await service.register(adapter)
            }
        }
        await service.register(ChromeSearchBookmarksTool(loadBookmarks: { bookmarks }))
        await service.register(ChromeOpenURLTool(urlOpener: { url in
            openedURLs.withLock { $0.append(url) }
            return true
        }))
        return (store, service)
    }

    @Test func snippetsLifecycleAndCopyableResultCard() async throws {
        let (_, service) = try await makeHarness()

        let created = await service.submit(ActionRequest(
            tool: "snippets_create",
            arguments: ["name": "工作邮箱与单位", "content": "niall@asky.work（Asky 工作室）", "keyword": ";mail"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(created.status == .completed)
        let snippetID = try #require(created.output?["id"]?.stringValue)

        let searched = await service.submit(ActionRequest(
            tool: "snippets_search",
            arguments: ["query": "邮箱"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(searched.status == .completed)
        let items = try #require(searched.output?.arrayValue)
        #expect(items.count == 1)
        #expect(items[0]["expandedText"]?.stringValue == "niall@asky.work（Asky 工作室）")

        let card = try #require(ToolResultCard.from(tool: "snippets_search", result: searched))
        #expect(card.kind == .snippet)
        #expect(card.action?.kind == .copyText)
        #expect(card.action?.target == "niall@asky.work（Asky 工作室）")

        // Modify and delete require user confirmation under autoReview.
        let modifyAttempt = await service.submit(ActionRequest(
            tool: "snippets_update",
            arguments: ["id": .string(snippetID), "content": "updated@asky.work"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(modifyAttempt.error?.code == .userRejected)

        let deleteAttempt = await service.submit(ActionRequest(
            tool: "snippets_delete",
            arguments: ["id": .string(snippetID)],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(deleteAttempt.error?.code == .userRejected)
    }

    @Test func bookmarksSearchAndBrowserOpen() async throws {
        let opened = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let bookmarks = [
            ChromeBookmark(title: "Asky 官方网站", url: URL(string: "https://asky.work")!, addedAt: Date()),
            ChromeBookmark(title: "GitHub Issues", url: URL(string: "https://github.com/Niall-Young/Asky/issues")!, addedAt: Date()),
        ]
        let (_, service) = try await makeHarness(bookmarks: bookmarks, openedURLs: opened)

        let searchRes = await service.submit(ActionRequest(
            tool: "chrome_search_bookmarks",
            arguments: ["query": "guanfang"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(searchRes.status == .completed)
        let rows = try #require(searchRes.output?.arrayValue)
        #expect(rows.count == 1)
        #expect(rows[0]["url"]?.stringValue == "https://asky.work")

        let searchCard = try #require(ToolResultCard.from(tool: "chrome_search_bookmarks", result: searchRes))
        #expect(searchCard.kind == .bookmark)
        #expect(searchCard.action?.kind == .openURL)
        #expect(searchCard.action?.target == "https://asky.work")

        let openRes = await service.submit(ActionRequest(
            tool: "chrome_open_url",
            arguments: ["url": "https://asky.work", "title": "Asky 官方网站"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(openRes.status == .completed)
        #expect(opened.withLock { $0.map(\.absoluteString) } == ["https://asky.work"])

        let unsafeRes = await service.submit(ActionRequest(
            tool: "chrome_open_url",
            arguments: ["url": "javascript:alert(1)"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(unsafeRes.status == .failed)
        #expect(unsafeRes.error?.code == .invalidArguments)
    }

    @Test func clipboardPrivacyDefaultOffAndOptInSearch() async throws {
        let (store, disabledService) = try await makeHarness()
        let clipboardStore = ClipboardStore(store)
        _ = try clipboardStore.insert(ClipboardItem(
            kind: .text,
            text: "secret-token@company.com",
            byteSize: 24,
            sourceApp: "Mail",
            sourceBundleID: "com.apple.mail",
            contentHash: "hash-mail-1"
        ))

        // Clipboard is excluded from enabledSources by default.
        let blocked = await disabledService.submit(ActionRequest(
            tool: "clipboard_search",
            arguments: ["query": "company.com"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(blocked.status == .rejected)
        #expect(blocked.error?.code == .sourceDisabled)

        // Enabling .clipboard unlocks search.
        let enabledService = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.clipboard], approvalMode: .autoReview) },
            presenter: { _ in .rejected }
        )
        await enabledService.register(ClipboardSearchTool(AskyBuiltinToolsConfig(store: store)))
        let allowed = await enabledService.submit(ActionRequest(
            tool: "clipboard_search",
            arguments: ["scope": "email"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(allowed.status == .completed)
        #expect(allowed.output?.arrayValue?.first?["text"]?.stringValue == "secret-token@company.com")
    }

    @Test func settingsInspectionCalculatorAndQuicklinks() async throws {
        let opened = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let ql = Quicklink(name: "GitHub 搜索", template: "https://github.com/search?q={query}", keyword: "ghs")
        let (_, service) = try await makeHarness(quicklinks: [ql], openedURLs: opened)

        let settingsRes = await service.submit(ActionRequest(
            tool: "asky_inspect_settings",
            arguments: ["topic": "all"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(settingsRes.status == .completed)
        #expect(settingsRes.output?["keywords"]?["snippets"]?.stringValue == "sn")
        #expect(settingsRes.output?["supportedUnits"]?["mass"]?.arrayValue?.isEmpty == false)

        let unitRes = await service.submit(ActionRequest(
            tool: "calculator_evaluate",
            arguments: ["expression": "5 kg to lb"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(unitRes.status == .completed)
        #expect(unitRes.output?["kind"]?.stringValue == "unit")
        let calcCard = try #require(ToolResultCard.from(tool: "calculator_evaluate", result: unitRes))
        #expect(calcCard.kind == .calculation)
        #expect(calcCard.action?.kind == .copyText)

        let openQL = await service.submit(ActionRequest(
            tool: "quicklinks_open",
            arguments: ["name": "GitHub 搜索", "query": "Asky"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(openQL.status == .completed, "quicklinks_open error: \(String(describing: openQL.error))")
        #expect(opened.withLock { $0.first?.absoluteString } == "https://github.com/search?q=Asky")
    }

    @Test func messageCapabilityTagsPersistInConversationStore() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-cap-tags-\(UUID().uuidString)")
        let store = try LocalStore(root: root)
        let conversations = ConversationStore(store)
        let cid = try conversations.create(title: "联动测试")
        var tag = MessageCapabilityTag(
            id: "source:snippets",
            source: .snippets,
            title: "文本片段",
            contextTitle: "工作邮箱",
            contextPayload: "niall@asky.work"
        )
        let legacy = try JSONEncoder().encode(tag)
        #expect(try JSONDecoder().decode(MessageCapabilityTag.self, from: legacy).utf16Offset == nil)
        tag.utf16Offset = 2
        let saved = try conversations.append(
            conversationID: cid,
            role: "user",
            text: "单位是什么",
            presentation: MessagePresentation(capabilityTags: [tag])
        )
        #expect(saved.presentation?.capabilityTags == [tag])
        let reloaded = conversations.messages(conversationID: cid, limit: 10)
        #expect(reloaded.first?.presentation?.capabilityTags == [tag])
        #expect(reloaded.first?.presentation?.capabilityTags?.first?.badgeText == "文本片段 · 工作邮箱")
    }
}

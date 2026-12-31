import Foundation
import Testing
@testable import Router

@Suite struct AskyURLRouteTests {
    private func parse(_ raw: String, terminalKeyword: String = LauncherInputState.defaultTerminalKeyword) throws -> Result<AskyURLRoute, AskyURLRouteError> {
        let url = try #require(URL(string: raw))
        return AskyURLRoute.parse(url, terminalKeyword: terminalKeyword)
    }

    @Test func pinFromClipboardRequiresScreenshotAndClipboardAccess() throws {
        let route = try parse("asky://command/screenshotPinFromClipboard").get()
        #expect(route.feature == .screenshot)
        #expect(route.targetSource == .clipboard)
    }

    // MARK: - Valid routes

    @Test func noteLinksAcceptOnlyLocalIdentifiers() throws {
        let id = UUID().uuidString
        let url = try #require(AskyURLRoute.noteURL(id: id))
        #expect(AskyURLRoute.parse(url) == .success(.note(id: id)))
        #expect(AskyURLRoute.noteURL(id: "not-a-note") == nil)
        for invalid in ["note/", "note/bad", "note/\(id)/other", "note/\(id)?delete=1", "note/\(id)#fragment"] {
            #expect(try parse("asky://" + invalid) == .failure(.malformedURL))
        }
    }

    @Test func validSearchRoutes() throws {
        #expect(try parse("asky://search") == .success(.search(query: nil)))
        #expect(try parse("asky://search/") == .success(.search(query: nil)))
        #expect(try parse("asky://search?q=swift") == .success(.search(query: "swift")))
        #expect(try parse("asky://search?q=%20%20") == .success(.search(query: nil)))
        #expect(try parse("asky://search?q=") == .success(.search(query: nil)))
    }

    @Test func validClipboardAndWindowsRoutes() throws {
        #expect(try parse("asky://clipboard") == .success(.clipboard(query: nil)))
        #expect(try parse("asky://clipboard?q=invoice") == .success(.clipboard(query: "invoice")))
        #expect(try parse("asky://windows") == .success(.windows(query: nil)))
        #expect(try parse("asky://windows?q=Xcode") == .success(.windows(query: "Xcode")))
    }

    @Test func validChatRoutes() throws {
        #expect(try parse("asky://chat") == .success(.chat(prompt: nil, startNewConversation: false)))
        #expect(try parse("asky://chat?prompt=hello") == .success(.chat(prompt: "hello", startNewConversation: false)))
        #expect(try parse("asky://chat?prompt=hello&new=1") == .success(.chat(prompt: "hello", startNewConversation: true)))
        #expect(try parse("asky://chat?new=true") == .success(.chat(prompt: nil, startNewConversation: true)))
        #expect(try parse("asky://chat?prompt=hello&new=0") == .success(.chat(prompt: "hello", startNewConversation: false)))
        #expect(try parse("asky://chat?prompt=hello&new=false") == .success(.chat(prompt: "hello", startNewConversation: false)))
    }

    @Test(arguments: [
        ("general", AskyURLSettingsTab.general),
        ("usage", .usage),
        ("apps", .apps), ("builtIn", .builtIn), ("systemActions", .systemActions),
        ("systemSettings", .systemSettings), ("system-settings", .systemSettings),
        ("quicklinks", .quicklinks), ("scriptCommands", .general), ("script-commands", .general), ("shortcutAliases", .shortcutAliases),
        ("snippets", .snippets), ("calendar", .calendar), ("windows", .windows), ("calculator", .calculator),
        ("sources", .dataAndMCP), ("mcp", .mcp), ("backup", .backup),
        ("extensions", .extensions),
        ("plugins", .extensions),
        ("search", .search),
        ("commands", .commands),
        ("clipboard", .clipboard),
        ("terminal", .terminal),
        ("windows", .windows),
        ("windowRooms", .windows),
        ("window-rooms", .windows),
        ("windows-rooms", .windows),
        ("shortcuts", .shortcuts),
        ("model", .model),
        ("quickActions", .quickActions),
        ("agent", .agent),
        ("voiceInput", .voiceInput),
        ("dataAndMCP", .dataAndMCP),
        ("dataandmcp", .dataAndMCP),
        ("data-and-mcp", .dataAndMCP),
        ("permissions", .permissions),
        ("about", .about),
    ])
    func validSettingsTabRoutes(_ segment: String, expected: AskyURLSettingsTab) throws {
        #expect(try parse("asky://settings/\(segment)") == .success(.settings(tab: expected)))
        #expect(try parse("asky://settings/\(segment)/") == .success(.settings(tab: expected)))
    }

    @Test func validSettingsRootAndColorPickerRoutes() throws {
        #expect(try parse("asky://settings") == .success(.settings(tab: nil)))
        #expect(try parse("asky://settings/") == .success(.settings(tab: nil)))
        #expect(try parse("asky://color-picker") == .success(.colorPicker))
        #expect(try parse("asky://color-picker/") == .success(.colorPicker))
    }

    // MARK: - Decoding and case normalization

    @Test func decodesUTF8SpecialCharactersAndMultilineChatPrompts() throws {
        let encoded = "你好 世界 & a=b?c#d".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
            .replacingOccurrences(of: "&", with: "%26")
            .replacingOccurrences(of: "=", with: "%3D")
            .replacingOccurrences(of: "?", with: "%3F")
            .replacingOccurrences(of: "#", with: "%23")
        #expect(try parse("asky://search?q=\(encoded)") == .success(.search(query: "你好 世界 & a=b?c#d")))
        #expect(try parse("asky://clipboard?q=%E4%B8%AD%E6%96%87%20123") == .success(.clipboard(query: "中文 123")))
        #expect(try parse("asky://chat?prompt=line1%0Aline2%09indented") == .success(.chat(prompt: "line1\nline2\tindented", startNewConversation: false)))
    }

    @Test func normalizesCaseAcrossSchemeRouteTabAndQueryKeys() throws {
        #expect(try parse("ASKY://SEARCH?Q=Swift") == .success(.search(query: "Swift")))
        #expect(try parse("AsKy://Settings/DATAANDMCP") == .success(.settings(tab: .dataAndMCP)))
        #expect(try parse("ASKY://CHAT?PROMPT=Hi&NEW=TRUE") == .success(.chat(prompt: "Hi", startNewConversation: true)))
        #expect(try parse("ASKY://COLOR-PICKER") == .success(.colorPicker))
    }

    // MARK: - Length bounds and malformed input rejection

    @Test func enforcesLengthLimits() throws {
        let maxSearch = String(repeating: "a", count: AskyURLRoute.maxSearchQueryLength)
        #expect(try parse("asky://search?q=\(maxSearch)") == .success(.search(query: maxSearch)))
        let overSearch = String(repeating: "a", count: AskyURLRoute.maxSearchQueryLength + 1)
        #expect(try parse("asky://search?q=\(overSearch)") == .failure(.queryTooLong(name: "q", limit: AskyURLRoute.maxSearchQueryLength)))
        #expect(try parse("asky://clipboard?q=\(overSearch)") == .failure(.queryTooLong(name: "q", limit: AskyURLRoute.maxSearchQueryLength)))
        #expect(try parse("asky://windows?q=\(overSearch)") == .failure(.queryTooLong(name: "q", limit: AskyURLRoute.maxSearchQueryLength)))

        let maxPrompt = String(repeating: "p", count: AskyURLRoute.maxChatPromptLength)
        #expect(try parse("asky://chat?prompt=\(maxPrompt)") == .success(.chat(prompt: maxPrompt, startNewConversation: false)))
        let overPrompt = String(repeating: "p", count: AskyURLRoute.maxChatPromptLength + 1)
        #expect(try parse("asky://chat?prompt=\(overPrompt)") == .failure(.queryTooLong(name: "prompt", limit: AskyURLRoute.maxChatPromptLength)))

        let hugeURL = "asky://search?q=" + String(repeating: "x", count: AskyURLRoute.maxURLLength)
        #expect(try parse(hugeURL) == .failure(.malformedURL))
    }

    @Test func rejectsUnsupportedSchemesAndMalformedURLs() throws {
        #expect(try parse("https://search?q=swift") == .failure(.unsupportedScheme))
        #expect(try parse("file:///etc/passwd") == .failure(.unsupportedScheme))
        #expect(try parse("asky2://search") == .failure(.unsupportedScheme))

        #expect(try parse("asky://") == .failure(.emptyRoute))
        #expect(try parse("asky:///") == .failure(.emptyRoute))
        #expect(try parse("asky:///search") == .failure(.malformedURL))
        #expect(try parse("asky://user:pass@search?q=swift") == .failure(.malformedURL))
        #expect(try parse("asky://search:8080?q=swift") == .failure(.malformedURL))
        #expect(try parse("asky://settings//model") == .failure(.malformedURL))

        #expect(AskyURLRoute.parse("asky://search?q=%ZZ") == .failure(.malformedURL))
        #expect(AskyURLRoute.parse("asky://search?q=abc%") == .failure(.malformedURL))
        #expect(try parse("asky://search?q=%FF%FE") == .failure(.malformedURL))

        #expect(try parse("asky://search?q=hello%00world") == .failure(.invalidParameter(name: "q")))
        #expect(try parse("asky://search?q=line1%0Aline2") == .failure(.invalidParameter(name: "q")))
        #expect(try parse("asky://chat?prompt=hello%00world") == .failure(.invalidParameter(name: "prompt")))
        #expect(try parse("asky://chat?prompt=hello&new=maybe") == .failure(.invalidParameter(name: "new")))
    }

    @Test func rejectsUnknownRoutesExtraPathsAndUnknownSettingsTabs() throws {
        for forbiddenRoute in ["terminal", "exec", "run", "shell", "plugins", "delete", "quit", "unknown"] {
            #expect(try parse("asky://\(forbiddenRoute)") == .failure(.unknownRoute(forbiddenRoute)))
        }
        #expect(try parse("asky://search/extra") == .failure(.unexpectedPath("/extra")))
        #expect(try parse("asky://clipboard/clear") == .failure(.unexpectedPath("/clear")))
        #expect(try parse("asky://windows/tile") == .failure(.unexpectedPath("/tile")))
        #expect(try parse("asky://chat/send") == .failure(.unexpectedPath("/send")))
        #expect(try parse("asky://color-picker/copy") == .failure(.unexpectedPath("/copy")))
        #expect(try parse("asky://settings/model/api-key") == .failure(.unexpectedPath("/model/api-key")))
        #expect(try parse("asky://settings/nonexistent") == .failure(.unknownSettingsTab("nonexistent")))
    }

    // MARK: - Security invariants

    @Test func blocksTerminalCommandPrefixesInSearchQuery() throws {
        #expect(try parse("asky://search?q=%3E%20rm%20-rf%20/") == .failure(.forbiddenTerminalCommand))
        #expect(try parse("asky://search?q=%20%20%3E%20ls") == .failure(.forbiddenTerminalCommand))
        #expect(try parse("asky://search?q=%3E%E3%80%80pwd") == .failure(.forbiddenTerminalCommand))
        #expect(try parse("asky://search?q=sh%20whoami", terminalKeyword: "sh") == .failure(.forbiddenTerminalCommand))

        // Non-terminal queries containing '>' remain valid plain search queries.
        #expect(try parse("asky://search?q=a%20%3E%20b") == .success(.search(query: "a > b")))
        #expect(try parse("asky://search?q=%3Efoo") == .success(.search(query: ">foo")))
    }

    @Test func chatRouteIgnoresAutoSendParametersAndNeverAutoSubmits() throws {
        let result = try parse("asky://chat?prompt=summarize%20notes&send=1&auto_send=true&submit=1")
        #expect(result == .success(.chat(prompt: "summarize notes", startNewConversation: false)))
    }

    // MARK: - Cold-start URL buffering

    @Test func pendingURLBufferQueuesBeforeReadyCapsCapacityAndDispatchesWhenReady() throws {
        var buffer = AskyPendingURLBuffer(capacity: 2)
        let u1 = try #require(URL(string: "asky://search?q=first"))
        let u2 = try #require(URL(string: "asky://clipboard?q=second"))
        let u3 = try #require(URL(string: "asky://windows?q=third"))
        let u4 = try #require(URL(string: "asky://settings/model"))

        #expect(!buffer.isReady)
        #expect(buffer.receive([u1]).isEmpty)
        #expect(buffer.receive([u2, u3]).isEmpty)

        let drained = buffer.markReadyAndDrain()
        #expect(buffer.isReady)
        #expect(drained == [u1, u2])
        #expect(buffer.markReadyAndDrain().isEmpty)

        // Hot wake dispatches immediately without buffering.
        #expect(buffer.receive([u4]) == [u4])
    }
}

@Suite struct AskyCommandLinkTests {
    @Test(arguments: AskyCommandLink.Kind.allCases)
    func roundTrip(kind: AskyCommandLink.Kind) throws {
        let id: String = switch kind {
        case .plugin: "test_plugin/search"
        case .windowRoom, .quicklink, .quicklinkSelection, .script: UUID().uuidString
        case .shortcut: "早安 & Coffee #1?"
        case .command, .snippet, .contact, .application, .shortcutID, .aiExtension, .fileSearch,
             .windowCommand, .systemAction, .systemSetting, .quickAction: "example-id"
        }
        let link = AskyCommandLink(kind, id)
        let url = try #require(link.url)
        #expect(AskyURLRoute.parse(url.absoluteString) == .success(.command(link)))
        #expect(link.requiresConsent == (kind != .command))
    }

    @Test(arguments: AskyURLSettingsTab.allCases)
    func settingsRoundTrip(tab: AskyURLSettingsTab) {
        let expected: AskyURLSettingsTab = tab == .scriptCommands ? .general : tab
        #expect(AskyURLRoute.parse("asky://settings/\(tab.rawValue)") == .success(.settings(tab: expected)))
    }

    @Test func volume() {
        for volume in 0...100 {
            let link = AskyCommandLink(.systemAction, "set-volume", query: String(volume))
            #expect(link.url.flatMap { try? AskyURLRoute.parse($0).get() } == .command(link))
        }
        for raw in ["-1", "101", "", "1.5", "abc", "1&q=2"] {
            if case .success = AskyURLRoute.parse("asky://system-action/set-volume?q=" + raw) {
                Issue.record("Invalid volume accepted")
            }
        }
    }

    @Test func parametersAndConsent() throws {
        for kind in [AskyCommandLink.Kind.command, .quicklink, .script, .plugin] {
            let id = kind == .plugin ? "my_plugin/search" : [.quicklink, .script].contains(kind) ? UUID().uuidString : "files"
            let link = AskyCommandLink(kind, id, query: "Swift & 中文 + #1?x=2%")
            let url = try #require(link.url)
            #expect(url.absoluteString.contains("%2B"))
            #expect(AskyURLRoute.parse(url.absoluteString) == .success(.command(link)))
            #expect(link.requiresConsent)
        }
        // Retired display search commands open the canonical window commands.
        for (legacy, canonical) in [("windowPreviousDisplay", "previous-display"), ("windowNextDisplay", "next-display")] {
            let link = AskyCommandLink(.command, legacy)
            #expect(link == AskyCommandLink(.windowCommand, canonical) && link.requiresConsent)
            #expect(AskyURLRoute.parse("asky://command/" + legacy) == .success(.command(link)))
            #expect(link.url?.absoluteString == "asky://window-command/" + canonical)
        }
        #expect(AskyCommandLink(.command, "files", query: String(repeating: "x", count: 513)).url == nil)
    }

    @Test(arguments: [
        "contact/id?q=delete", "contact/id/delete", "contact/%00", "command/terminal", "command/quit", "command/exec", "command/files?send=true",
        "command/files?q=a&Q=b", "command/files?q=a%0Ab", "command/files#x",
        "command/files/extra", "plugin/a", "plugin/a/b/c", "plugin/a%2Fb", "plugin/../b",
        "window-room/missing", "quicklink/123", "script/foo", "script/123?q=hello", "window-command/left-half?q=1",
        "system-action/lock-screen?q=x", "snippet/%00", "shortcut/--help", "quick-action/"
    ])
    func rejectsInvalidCommandLinks(_ path: String) {
        guard case .failure = AskyURLRoute.parse("asky://" + path) else {
            Issue.record("Unexpected accepted command link: \(path)")
            return
        }
    }
}

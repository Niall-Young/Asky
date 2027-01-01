import Contracts
import ToolService
import Foundation
import Testing
import os
@testable import AgentHost

@Suite(.timeLimit(.minutes(1)))
struct LocalAITests {
    private func fixture(_ source: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ("#!/usr/bin/python3\nimport json, sys\nemit=lambda x:print(json.dumps(x),flush=True)\n" + source)
            .write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private let messages: [JSONValue] = [["role": "system", "content": "private-system"],
                                         ["role": "user", "content": "private-input"]]
    private let tools: [JSONValue] = [["function": ["name": "lookup", "description": "read", "parameters": ["type": "object"]]]]
    private let config = RuntimeLaunchConfig(baseURL: "", model: "test", apiKey: "", reasoningEffort: .medium)

    @Test func roundTripAndLegacy() throws {
        var cfg = ModelConfiguration(baseURL: URL(string: "asky-local://codex")!, modelName: "test", credentialRef: "local")
        cfg.localProvider = .codex
        cfg.localEfforts = [.low, .medium, .xhigh]
        let decoder = JSONDecoder()
        #expect(try decoder.decode(ModelConfiguration.self, from: JSONEncoder().encode(cfg)) == cfg)
        let old = Data(#"{"baseURL":"https://example.com","modelName":"legacy","credentialRef":"key"}"#.utf8)
        #expect(try decoder.decode(ModelConfiguration.self, from: old).localProvider == nil)
        let wire = try HostMessage.configure(baseURL: "", model: "test", apiKey: "", localProvider: .claude,
                                             tools: [], maxToolRounds: 2).encoded()
        #expect(try decoder.decode(JSONValue.self, from: wire)["localProvider"] == "claude")
    }

    @Test func codexRPC() async throws {
        let url = try fixture(#"""
        assert 'private-input' not in str(sys.argv) and 'private-system' not in str(sys.argv)
        for line in sys.stdin:
            x=json.loads(line)
            m=x['method']; p=x['params']; r={}
            if m=='initialized': continue
            if m=='account/read': r={'account':{'type':'chatgpt','planType':'pro'}}
            if m=='config/read':
                disabled='mcp_servers.foreign.enabled=false' in sys.argv
                r={'config':{'mcp_servers':{'foreign':{'enabled':not disabled}}}}
            if m=='model/list':
                r={'data':[{'model':'test','defaultReasoningEffort':'medium','inputModalities':['text','image'],
                  'supportedReasoningEfforts':[{'reasoningEffort':'medium'}]},{'model':'secret','hidden':True}]}
            if m=='thread/start':
                assert disabled and p['ephemeral'] and p['sandbox']=='read-only'
                assert p['baseInstructions']=='private-system'
                tools=p['dynamicTools'];r={'thread':{'id':'t'}}
            emit({'id':x['id'],'result':r})
            if m=='turn/start':
                assert p['effort']=='medium' and p['input'][0]['text']=='private-input'
                if tools:
                    emit({'id':44,'method':'item/tool/call','params':{'threadId':'t','tool':'lookup','arguments':{'x':1}}})
                else:
                    for part in ['你','好']: emit({'method':'item/agentMessage/delta','params':{'threadId':'t','delta':part}})
                    emit({'method':'turn/completed','params':{'threadId':'t','turn':{'status':'completed'}}})
        """#)
        defer { try? FileManager.default.removeItem(at: url) }
        let client = LocalAIClient(.codex, executable: url)
        let catalog = try await client.probe()
        #expect(catalog.plan == "pro")
        #expect(catalog.models.map(\.id) == ["test"])
        #expect(catalog.models.first?.preferred == .medium)
        #expect(catalog.models.first?.images == true)
        let stream = OSAllocatedUnfairLock(initialState: "")
        let answer = try await client.complete(config: config, messages: messages, tools: []) { piece in
            stream.withLock { $0 += piece }
        }
        #expect(answer.text == "你好")
        #expect(stream.withLock { $0 } == "你好")
        let call = try await client.complete(config: config, messages: messages, tools: tools) { _ in }
        #expect(call.calls.first?["function"]?["name"] == "lookup")
    }

    @Test func claudeAndImages() async throws {
        let url = try fixture(#"""
        assert '--tools' in sys.argv or 'auth' in sys.argv
        if 'auth' in sys.argv:emit({'loggedIn':True});sys.exit()
        req=json.loads(input())
        if '--model' not in sys.argv:
            emit({'type':'control_response','response':{'response':{'models':[
              {'value':'sonnet','resolvedModel':'claude-test','supportedEffortLevels':['low','high']}]}}})
            sys.exit()
        assert 'private-system' not in str(sys.argv)
        block=json.loads(input())['message']['content'][1]
        assert block['source']['data']=='YWJj'
        if '--mcp-config' in sys.argv:
            emit({'type':'control_request','request_id':'r','request':{'subtype':'mcp_message','server_name':'asky',
              'message':{'method':'tools/list','id':1}}})
            assert json.loads(input())['response']['response']['mcp_response']['result']['tools'][0]['name']=='lookup'
            emit({'type':'control_request','request_id':'s','request':{'subtype':'mcp_message','server_name':'asky',
              'message':{'method':'tools/call','params':{'name':'lookup','arguments':{}}}}})
        else:
            emit({'type':'stream_event','event':{'delta':{'type':'text_delta','text':'ok'}}})
            emit({'type':'result','is_error':False,'result':'ok'})
        """#)
        defer { try? FileManager.default.removeItem(at: url) }
        let client = LocalAIClient(.claude, executable: url)
        let catalog = try await client.probe()
        #expect(catalog.models.first?.efforts == [.low, .high])
        let input: [JSONValue] = [["role": "user", "content": [["type": "image_url", "image_url": ["url": "data:image/png;base64,YWJj"]]]]]
        let reply = try await client.complete(config: config, messages: input, tools: []) { _ in }
        #expect(reply.text == "ok")
        let call = try await client.complete(config: config, messages: input, tools: tools) { _ in }
        #expect(call.calls.first?["function"]?["name"] == "lookup")
    }

    @Test func otherCLIs() async throws {
        let url = try fixture(#"""
        import os
        if 'status' in sys.argv:emit({'loggedIn':True})
        elif '--list-models' in sys.argv:print('test - Cursor')
        elif '--version' in sys.argv:print('opencode v2.0.1')
        elif 'models' in sys.argv:print('vendor/model')
        elif 'run' in sys.argv:
            conf=json.loads(os.environ['OPENCODE_CONFIG_CONTENT'])
            assert conf['agents']['asky']['permissions']==[{'action':'*','resource':'*','effect':'deny'}]
            assert 'private-input' in sys.stdin.read()
            emit({'type':'text','part':{'text':'reply'}})
        else:
            assert 'ask' in sys.argv and 'private-input' in sys.stdin.read()
            emit({'type':'result','result':'reply'})
        """#)
        defer { try? FileManager.default.removeItem(at: url) }
        for kind in [LocalAIProvider.cursor, .opencode] {
            let client = LocalAIClient(kind, executable: url)
            let list = try await client.probe()
            #expect(list.models.count == 1)
            let reply = try await client.complete(config: config, messages: messages, tools: []) { _ in }
            #expect(reply.text == "reply")
        }
    }

    @Test func bridgeStreamRequiresResultOnlyForCursor() async throws {
        let url = try fixture("""
        assert 'private-input' in sys.stdin.read()
        emit({'type':'text','part':{'text':'a'}})
        emit({'type':'assistant','message':{'content':[{'text':'b'}]}})
        """)
        defer { try? FileManager.default.removeItem(at: url) }
        let cursor = LocalAIClient(.cursor, executable: url)
        await #expect(throws: LocalAIError.disconnected) {
            _ = try await cursor.complete(config: config, messages: messages, tools: []) { _ in }
        }
        let openCode = LocalAIClient(.opencode, executable: url)
        let reply = try await openCode.complete(config: config, messages: messages, tools: []) { _ in }
        #expect(reply.text == "ab" && reply.rawFinishReason == "stop")
    }

    @Test func bridgeStreamSkipsUnlistedToolsAndStopsAtFirstAllowedCall() async throws {
        let url = try fixture("""
        sys.stdin.read()
        emit({'type':'tool_call','name':'unlisted'})
        emit({'type':'text','part':{'text':'before'}})
        emit({'type':'tool_call','name':'lookup','id':'first'})
        emit({'type':'tool_call','name':'lookup','id':'second'})
        """)
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: url)
        }
        for (kind, path, key) in [(LocalAIProvider.cursor, ".cursor/mcp.json", "mcpServers"),
                                  (.opencode, ".config/opencode/opencode.json", "mcp")] {
            let file = home.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let settings: JSONValue = .object([key: ["asky": ["command": "asky-mcp"]]])
            try settings.canonicalData().write(to: file)
            let client = LocalAIClient(kind, executable: url, homeDirectory: home)
            let events = OSAllocatedUnfairLock(initialState: 0)
            let reply = try await client.complete(config: config, messages: messages, tools: tools, delta: { _ in },
                                                  onActivity: { events.withLock { $0 += 1 } })
            #expect(events.withLock { $0 } == 3)
            #expect(reply.text == "before" && reply.calls.count == 1)
            #expect(reply.calls.first?["id"] == "first")
        }
    }

    @Test func failureAndStop() async throws {
        let url = try fixture(#"""
        import time
        if 'auth' in sys.argv: emit({'loggedIn':False});sys.exit(1)
        else: time.sleep(30)
        """#)
        defer { try? FileManager.default.removeItem(at: url) }
        let client = LocalAIClient(.claude, executable: url)
        await #expect(throws: LocalAIError.signedOut) { _ = try await client.probe() }
        let task = Task { try await client.complete(config: config, messages: messages, tools: []) { _ in } }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        await #expect(throws: LocalAIError.timeout) {
            _ = try await client.run(timeout: 0.2) { try $0.capture([]) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASKY_LOCAL_AI_PROBE"] == "1"))
    func installedCatalogs() async throws {
        for provider in [LocalAIProvider.codex, .claude] where LocalAICatalog.installed(provider) {
            let result = try await LocalAICatalog.connect(provider)
            #expect(!result.models.isEmpty)
            print("\(provider.title) models: \(result.models.count)")
        }
    }
}

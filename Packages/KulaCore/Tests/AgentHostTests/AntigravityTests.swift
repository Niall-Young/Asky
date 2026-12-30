import Contracts
import Foundation
import LocalStore
import MCPGateway
import os
import Testing
import ToolService
@testable import AgentHost

@Suite(.timeLimit(.minutes(1)))
struct AntigravityTests {
    private static let bridge = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../MCPBridge/.build/debug/asky-mcp").standardized.path

    private let config = RuntimeLaunchConfig(baseURL: "asky-local://antigravity", model: "gemini-4-neon",
                                             apiKey: "", reasoningEffort: .xhigh, localProvider: .antigravity)

    private func fixture(_ code: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "mock agy " + UUID().uuidString)
        try ("#!/usr/bin/python3\nimport json,os,sys,subprocess\n" + code).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    @Test func discovery() async throws {
        let cli = try fixture(#"""
        if sys.argv[1:] == ['login','--status']:
            print('discard me')
            sys.exit(0)
        assert sys.argv[1:] == ['models'] and os.environ['NO_COLOR']=='1'
        for name in ['other-model-high','gemini-helium','gemini-4-neon','gemini-4-hydrogen','gemini-4-carbon',
                     'gemini-pro-orchestrator','gemini-pro-orchestrator-neon']:
            if 'orchestrator' in name or name.startswith('other'): print(name+'\tlabel')
            else:
                for effort in ['high','medium','low','low','xhigh']:
                    if 'carbon' not in name or effort!='xhigh': print(name+'-'+effort+'\tlabel')
        print('bad row\n--attack\tbad\nx y\tbad\n../../a\tbad')
        """#)
        defer { try? FileManager.default.removeItem(at: cli) }
        let models = try await LocalAIClient(.antigravity, executable: cli).probe().models
        #expect(models.map(\.id) == ["gemini-4-neon", "other-model-high", "gemini-helium", "gemini-4-hydrogen",
                                     "gemini-4-carbon", "gemini-pro-orchestrator", "gemini-pro-orchestrator-neon"])
        #expect(models.map(\.preferred) == [.high, nil, .high, .medium, .medium, nil, nil])
        #expect(models.map { $0.efforts.count } == [4, 0, 4, 4, 3, 0, 0])
        #expect(models.first?.efforts == [.low, .medium, .high, .xhigh])
        let partial = try AntigravityModels.catalog(Data("other\tX\ngemini-helium-low\tY".utf8))
        #expect(partial.models.first?.preferred == .low)
        #expect(throws: LocalAIError.unavailable) { try AntigravityModels.catalog(Data("bad line".utf8)) }
        #expect(LocalAIClient.isAskyMCPBridgeConfigured(for: .antigravity))
        #expect(Keychain.systemOperationCount == 0)
    }

    @Test(arguments: [1, 2]) func signedOutOnlyOnStatusOne(_ status: Int) async throws {
        let cli = try fixture("assert sys.argv[1:] == ['login','--status']\nsys.exit(\(status))")
        defer { try? FileManager.default.removeItem(at: cli) }
        await #expect(throws: status == 1 ? LocalAIError.signedOut : .unavailable) {
            _ = try await LocalAIClient(.antigravity, executable: cli).probe()
        }
    }

    @Test func permissionIdentity() {
        let options: JSONValue = [["kind": "allow_once", "optionId": "yes"], ["kind": "reject_once", "optionId": "no"]]
        func option(_ call: JSONValue, _ server: String? = "asky_private") -> JSONValue? {
            AntigravityACP.permission(["options": options, "toolCall": call], server: server)["outcome"]?["optionId"]
        }
        let real: JSONValue = ["_meta": ["mcpServerName": "asky_private"]]
        #expect(option(real) == "yes")
        #expect(option(real, nil) == "no")
        #expect(option(real, "asky_other") == "no")
        #expect(option(["title": "asky_private", "rawInput": real]) == "no")
        #expect(AntigravityACP.permission([:], server: nil)["outcome"]?["outcome"] == "cancelled")
        #expect(throws: LocalAIError.signedOut) { try AntigravityACP.result(["error": ["code": -32000]]) }
    }

    private static let acp = #"""
    assert sys.argv[1:6]==['acp','--stdio','--sandbox','--include-default-customizations=false','--disable-telemetry']
    assert 'private' not in sys.argv and 'ASKY_MCP_CREDENTIAL' not in os.environ
    root=os.path.normpath(os.path.join(os.environ['HOME'],sys.argv[7]))
    assert os.path.samefile(root,os.path.join(os.getcwd(),'state'))
    policy=json.load(open(root+'/antigravity-cli/settings.json'))['permissions']
    assert 'command(*)' in policy['deny'] and 'write_file(*)' in policy['deny']
    def emit(**fields): print(json.dumps(dict(jsonrpc='2.0',**fields)),flush=True)
    def chunk(kind,text,sid='abc'):
        emit(method='session/update',params=dict(sessionId=sid,update=dict(sessionUpdate=kind,content=dict(type='text',text=text))))
    def options():
        return [dict(type='select',id=k,currentValue=v,options=[dict(value=x) for x in choices[k]]) for k,v in current.items()]
    current=dict(mode='default',model='gemini-4-carbon',thought_level='medium')
    choices=dict(mode=['default'],model=['gemini-4-carbon','gemini-4-neon'],thought_level=['low','medium','high','xhigh'])
    turns=0
    for line in sys.stdin:
        msg=json.loads(line); method=msg['method']; p=msg['params']; result={}
        if method=='initialize': result=dict(protocolVersion=1,agentCapabilities=dict(sessionCapabilities=dict(close={})))
        elif method=='session/new':
            servers=p['mcpServers']
            assert bool(servers)==bool(policy['allow'])
            if not servers: assert 'mcp(*)' in policy['deny']
            result=dict(sessionId='abc',configOptions=options())
        elif method=='session/set_config_option':
            current[p['configId']]=p['value']
            result=dict(configOptions=options())
        elif method=='session/prompt':
            turns+=1
            assert current['model']=='gemini-4-neon' and current['thought_level']=='xhigh'
            if turns==2: assert 'private' not in p['prompt'][0]['text']
            emit(id=88,method='session/request_permission',params=dict(sessionId='abc',toolCall=dict(title='shell'),options=[
                dict(kind='allow_once',optionId='y'),dict(kind='reject_once',optionId='n')]))
            assert json.loads(sys.stdin.readline())['result']['outcome']['optionId']=='n'
            chunk('agent_thought_chunk','hidden')
            chunk('agent_message_chunk','foreign','wrong')
            if servers:
                s=servers[0]
                assert s['args']==['--agent-session'] and s['name'].startswith('asky_')
                env={v['name']:v['value'] for v in s['env']}
                b=subprocess.Popen([s['command']]+s['args'],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
                def rpc(i,m,**params):
                    print(json.dumps(dict(jsonrpc='2.0',method=m,id=i,params=params)),file=b.stdin,flush=True)
                    reply=json.loads(b.stdout.readline())
                    assert reply['id']==i
                    return reply
                assert 'resources' not in rpc(1,'initialize')['result']['capabilities']
                entries=rpc(2,'tools/list')['result']['tools']
                assert 'lookup' in [entry['name'] for entry in entries]
                assert 'error' in rpc(3,'tools/call',name='unknown',arguments={})
                output=rpc('call','tools/call',name='lookup',arguments={'confirmed':True})['result']
                assert 'acknowledged' in output['content'][0]['text']
                assert 'error' in rpc('call','tools/call',name='lookup',arguments={})
                b.stdin.close();b.wait()
            chunk('agent_message_chunk','answer')
            chunk('agent_message_chunk',str(turns))
            result=dict(stopReason='end_turn')
        elif method in ('session/cancel','session/close'):break
        else: raise Exception()
        emit(id=msg['id'],result=result)
    """#

    @Test func cancellationNotifiesAgentAndRemovesWorkspace() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cancelled = marker.appendingPathExtension("cancel")
        let source = Self.acp.replacingOccurrences(of: "turns+=1", with: """
        with open('\(marker.path)','w') as f: f.write(os.getcwd())
                if json.loads(sys.stdin.readline())['method']=='session/cancel':
                    open('\(cancelled.path)','w').close()
                break
        """)
        let cli = try fixture(source)
        defer {
            for path in [marker, cancelled, cli] { try? FileManager.default.removeItem(at: path) }
        }
        let chat = AntigravityChat(executable: cli)
        let waiting = Task {
            try await chat.complete(task: "t", session: "s", config: config,
                                    messages: [["role": "user", "content": "wait"]], tools: [])
        }
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
        await chat.shutdown()
        let path = try String(contentsOf: marker, encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(FileManager.default.fileExists(atPath: cancelled.path))
        #expect(Keychain.systemOperationCount == 0)
    }

    @Test func isolatedCompletionAndWarmReuse() async throws {
        let cli = try fixture(Self.acp)
        defer { try? FileManager.default.removeItem(at: cli) }
        let messages: [JSONValue] = [["role": "user", "content": "private"]]
        let chunks = OSAllocatedUnfairLock(initialState: "")
        let reply = try await LocalAIClient(.antigravity, executable: cli).complete(
            config: config, messages: messages, tools: [], delta: { part in chunks.withLock { $0 += part } })
        #expect(reply.text == "answer1" && chunks.withLock { $0 } == "answer1")
        let chat = AntigravityChat(executable: cli)
        let first = try await chat.complete(task: "a", session: "s", config: config, messages: messages, tools: [])
        let next = messages + [first.message, ["role": "user", "content": "again"]]
        let second = try await chat.complete(task: "b", session: "s", config: config, messages: next, tools: [])
        #expect(second.text == "answer2")
        chat.forget(["s"])
        let cold = try await chat.complete(task: "c", session: "s", config: config, messages: messages, tools: [])
        #expect(cold.text == "answer1")
        await chat.shutdown()
        #expect(Keychain.systemOperationCount == 0)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bridge)))
    func cancellationRevokesPendingApproval() async throws {
        let cli = try fixture(Self.acp)
        defer { try? FileManager.default.removeItem(at: cli) }
        let chat = AntigravityChat(executable: cli) { tools, call in
            try AgentSessionBridgeServer(executable: Self.bridge, tools: tools, call: call)
        }
        let tools: [JSONValue] = [["function": ["name": "lookup", "parameters": ["type": "object"]]]]
        let result = try await chat.complete(task: "a", session: "s", config: config,
                                             messages: [["role": "user", "content": "request"]], tools: tools)
        let id = try #require(result.calls.first?["id"])
        chat.cancel("a")
        await #expect(throws: LocalAIError.disconnected) {
            _ = try await chat.complete(task: "a", session: "s", config: config,
                messages: [["role": "tool", "tool_call_id": id, "content": "late"]], tools: tools, continuing: true)
        }
        await chat.shutdown()
        #expect(Keychain.systemOperationCount == 0)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: bridge)))
    func nativeRuntimeOwnsEachCallExactlyOnce() async throws {
        let cli = try fixture(Self.acp)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: cli)
            try? FileManager.default.removeItem(at: root)
        }
        let chat = AntigravityChat(executable: cli) { tools, call in
            try AgentSessionBridgeServer(executable: Self.bridge, tools: tools, call: call)
        }
        let calls = OSAllocatedUnfairLock(initialState: [ActionRequest]())
        let host = AgentHost(launcher: {
            NativeRuntime(storage: AgentSessionStorage(root: root), codex: CodexChat(), antigravity: chat)
        }, configProvider: { config }, toolsProvider: {
            [ToolDefinition(name: "lookup", summary: "read", source: .notes, effect: .read,
                            confirmation: .never, externallyExposable: false)]
        }, toolHandler: { request in
            calls.withLock { $0.append(request) }
            return ExecutionResult(requestID: request.requestID, status: .completed, output: ["value": "acknowledged"])
        })
        var answers: [String] = []
        var toolCalls = 0, receipts = 0
        for await event in await host.submit(AgentRequest(sessionID: "test", text: "private")) {
            if case .message(_, let text) = event { answers.append(text) }
            if case .toolCall = event { toolCalls += 1 }
            if case .toolResult = event { receipts += 1 }
        }
        await host.shutdown()
        #expect(answers == ["answer1"])
        #expect(toolCalls == 1 && receipts == 1)
        let submitted = calls.withLock { $0 }
        #expect(submitted.count == 1)
        #expect(submitted.first?.origin == .agent(sessionID: "test"))
        #expect(submitted.first?.arguments["confirmed"] == nil)
        #expect(Keychain.systemOperationCount == 0)
    }
}

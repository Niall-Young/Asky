import Contracts
import Foundation
import Testing
import os
import ToolService
@testable import AgentHost

@Suite(.timeLimit(.minutes(1)))
struct CodexChatTests {
    private let config = RuntimeLaunchConfig(baseURL: "", model: "test", apiKey: "", localProvider: .codex)

    /// Isolated JSONL server. The only data written is the protocol trace for this test.
    private final class Stub: Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var executable: URL { root.appendingPathComponent("codex") }
        var trace: [String] {
            (try? String(contentsOf: root.appendingPathComponent("trace"), encoding: .utf8))?
                .split(separator: "\n").map(String.init) ?? []
        }
        deinit { try? FileManager.default.removeItem(at: root) }
        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try #"""
            #!/usr/bin/python3
            import json,sys,time,os
            def log(s):
                with open(os.path.join(os.path.dirname(__file__),'trace'),'a') as f: print(s,file=f)
            def emit(x): print(json.dumps(x),flush=True)
            def event(m,**p): emit(dict(method=m,params=dict(threadId=t,turnId=u,**p)))
            def answer():
                event('item/agentMessage/delta',delta='ok')
                event('turn/completed',turn=dict(id=u,status='completed'))
            def call(n):
                name='calendar_search_events' if n==0 else 'calendar_create_event'
                emit(dict(id='rpc'+str(n),method='item/tool/call',params=dict(threadId=t,turnId=u,
                     tool=name,arguments=dict(userRequested=True,title='item'+str(n)))))
            log('launch')
            if os.path.exists(os.path.join(os.path.dirname(__file__),'stall-bootstrap')):
                time.sleep(10)
            counter=0
            turn=0
            for l in sys.stdin:
                x=json.loads(l)
                m=x.get('method')
                if m=='initialized': continue
                if m is None:
                    r=x['result']
                    assert r['success'] and r['contentItems'][0]['type']=='inputText'
                    n=int(x['id'][3:])
                    assert json.loads(r['contentItems'][0]['text'])['status']=='completed'
                    log('result'+str(n))
                    if text=='disconnect': sys.exit(0)
                    if n==10: answer()
                    elif n!=0: call(n+1)
                    continue
                p=x['params']; r={}
                if m=='account/read': r={'account':{'type':'chatgpt'}}
                if m=='config/read':
                    servers={}
                    if os.path.exists(os.path.join(os.path.dirname(__file__),'config.toml')):
                        servers['foreign']={'enabled':'mcp_servers.foreign.enabled=false' not in sys.argv}
                    r={'config':{'mcp_servers':servers}}
                if m=='thread/start':
                    assert p['ephemeral'] and p['sandbox']=='read-only'
                    counter+=1
                    t=str(counter)
                    r={'thread':{'id':t}}
                if m=='turn/interrupt': log('interrupt '+p['threadId']+' '+p['turnId'])
                if m=='turn/start':
                    turn+=1
                    t=p['threadId']; u=str(turn)
                    text=p['input'][0]['text']
                    log('start '+t+' '+str(len(text)))
                    r={'turn':{'id':u}}
                    if text=='delay':
                        time.sleep(.3)
                        event('turn/started',turn={'id':u})
                    if text=='ackOnly': time.sleep(.3)
                emit(dict(id=x['id'],result=r))
                if m!='turn/start': continue
                if text in ['delay','ackOnly','wait']: continue
                if text=='stall':
                    for i in range(25):
                        event('thread/tokenUsage/updated')
                        time.sleep(.025)
                elif text in ['disconnect','paused']: call(10)
                elif 'batch' in text:
                    call(0); call(1)
                else: answer()
            """#.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }

        func wait(for prefix: String) async throws {
            for _ in 0..<400 {
                if trace.contains(where: { $0.hasPrefix(prefix) }) { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("Missing event \(prefix): \(trace)")
        }
    }

    @Test func discoversOnlySafeMCPTableNamesBeforeLaunch() {
        let config = """
        # [mcp_servers.ignore]
        [mcp_servers.one] # comment
        [mcp_servers.one.env]
        [ mcp_servers . "two-2" ]
        [mcp_servers.'three_3']
        [mcp_servers."unsafe.key"]
        [projects."mcp_servers.other"]
        """
        #expect(CodexSession.serverNames(in: config) == ["one", "three_3", "two-2"])
    }

    @Test func disablesConfiguredServersOnTheFirstLaunch() throws {
        let stub = try Stub()
        let configURL = stub.root.appending(path: "config.toml")
        try "[mcp_servers.foreign] # configured".write(to: configURL, atomically: true, encoding: .utf8)
        let cli = try LocalAIProcess(stub.executable, timeout: 15, cancelled: OSAllocatedUnfairLock(initialState: false))
        defer { cli.cleanup() }
        _ = try CodexSession(cli, forChat: true, configURL: configURL)
        #expect(stub.trace == ["launch"])
    }

    @Test func cancellationDuringBootstrapReleasesQueuedAndLaunchingCallers() async throws {
        let stub = try Stub()
        let marker = stub.root.appending(path: "stall-bootstrap")
        try Data().write(to: marker)
        let chat = CodexChat(executable: stub.executable)
        let prompts: [JSONValue] = [["role": "user", "content": "hello"]]
        let launching = Task {
            try await chat.complete(task: "a", session: "a", config: config, messages: prompts, tools: [])
        }
        try await stub.wait(for: "launch")
        let queued = Task {
            try await chat.complete(task: "b", session: "b", config: config, messages: prompts, tools: [])
        }
        try await Task.sleep(for: .milliseconds(80))
        let start = ContinuousClock.now
        queued.cancel()
        await #expect(throws: CancellationError.self) { _ = try await queued.value }
        chat.cancel("a")
        await #expect(throws: CancellationError.self) { _ = try await launching.value }
        #expect(start.duration(to: .now) < .seconds(2))
        try FileManager.default.removeItem(at: marker)
        let reply = try await chat.complete(task: "c", session: "c", config: config, messages: prompts, tools: [])
        #expect(reply.text == "ok")
        #expect(start.duration(to: .now) < .seconds(5))
        await chat.shutdown()
    }

    @Test func batchUsesOneTurnAndPreservesAllResults() async throws {
        let stub = try Stub()
        let chat = CodexChat(executable: stub.executable)
        let storage = AgentSessionStorage(root: stub.root)
        let definitions = [
            ToolDefinition(name: "calendar_search_events", summary: "lookup", source: .calendar, effect: .read, confirmation: .never, externallyExposable: false),
            ToolDefinition(name: "calendar_create_event", summary: "create", source: .calendar, effect: .write, confirmation: .createDirectOtherwiseConfirm, externallyExposable: false)
        ]
        let host = AgentHost(launcher: { NativeRuntime(storage: storage, codex: chat) },
                             configProvider: { config }, toolsProvider: { definitions }) { req in
            let read = req.tool == "calendar_search_events"
            return ExecutionResult(requestID: req.requestID, status: .completed, output: [], readback: read ? nil : ["id": .string(req.requestID)])
        }
        let events = await collect(await host.submit(AgentRequest(sessionID: "s", text: "batch")))
        #expect(finalState(events) == .completed)
        #expect(events.compactMap { if case .toolResult(_, let r) = $0 { r.requestID } else { nil } }.count == 11)
        #expect(stub.trace.filter { $0.hasPrefix("start") }.count == 1)
        #expect(stub.trace.filter { $0.hasPrefix("result") } == (0...10).map { "result\($0)" })
        let saved = try await storage.load(sessionID: "s", legacyPath: nil)
        #expect(saved.filter { $0["role"] == "tool" }.count == 11)
        await host.shutdown()
    }

    @Test func onlyMatchingPlainTextHistoryCanReuseAThread() async throws {
        let stub = try Stub()
        let chat = CodexChat(executable: stub.executable)
        let a: JSONValue = ["role":"user","content":"one"]
        let b: JSONValue = ["role":"user","content":"two"]
        let file: JSONValue = ["role":"user","content":"<attachment name=pdf>data</attachment>"]
        let reply = NativeCompletion(text: "ok").message
        for (i, messages) in [[a], [a, reply, b], [b], [b, reply, file], [b, reply, file, reply, a]].enumerated() {
            let answer = try await chat.complete(task: String(i), session: "s", config: config, messages: messages, tools: [])
            #expect(answer.text == "ok")
        }
        #expect(stub.trace.filter { $0 == "launch" }.count == 1)
        let turns = stub.trace.filter { $0.hasPrefix("start") }
        #expect(turns.map { String($0.split(separator: " ")[1]) } == ["1","1","2","3","4"])
        #expect(turns[1] == "start 1 3")
        _ = try await chat.complete(task: "new", session: "s", config: config, messages: [a], tools: [])
        var changed = config
        changed.reasoningEffort = .high
        _ = try await chat.complete(task: "changed", session: "s", config: changed, messages: [a, reply, b], tools: [])
        #expect(stub.trace.last?.hasPrefix("start 6 ") == true)
        await chat.shutdown()
    }

    @Test(arguments: ["delay", "ackOnly", "wait"])
    func stopBeforeOrAfterTurnID(prompt: String) async throws {
        let stub = try Stub()
        let chat = CodexChat(executable: stub.executable)
        let task = Task { try await chat.complete(task: "a", session: "s", config: config,
                                                  messages: [["role":"user","content":.string(prompt)]], tools: []) }
        try await stub.wait(for: "start")
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let reply = try await chat.complete(task: "b", session: "second", config: config,
                                            messages: [["role":"user","content":"another"]], tools: [])
        #expect(reply.text == "ok")
        try await stub.wait(for: "interrupt")
        #expect(stub.trace.filter { $0.hasPrefix("interrupt") } == ["interrupt 1 1"])
        await chat.shutdown()
    }

    @Test func heartbeatsDoNotExtendProgressDeadline() async throws {
        let stub = try Stub()
        let chat = CodexChat(executable: stub.executable, progressTimeout: 0.2)
        await #expect(throws: LocalAIError.timeout) {
            _ = try await chat.complete(task: "a", session: "s", config: config,
                                        messages: [["role":"user","content":"stall"]], tools: [])
        }
        await chat.shutdown()
    }

    @Test func stoppingOneSessionDoesNotInterruptAnother() async throws {
        let stub = try Stub()
        let chat = CodexChat(executable: stub.executable)
        let first = Task { try await chat.complete(task: "a", session: "one", config: config,
                                                   messages: [["role":"user","content":"wait"]], tools: []) }
        try await stub.wait(for: "start 1")
        let other = try await chat.complete(task: "b", session: "two", config: config,
                                            messages: [["role":"user","content":"two"]], tools: [])
        #expect(other.text == "ok")
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        try await stub.wait(for: "interrupt 1 1")
        chat.forget(["two"])
        _ = try await chat.complete(task: "c", session: "two", config: config,
                                   messages: [["role":"user","content":"two"], other.message,
                                              ["role":"user","content":"again"]], tools: [])
        #expect(stub.trace.filter { $0 == "launch" }.count == 1)
        #expect(stub.trace.last?.hasPrefix("start 3 ") == true)
        await chat.shutdown()
    }

    @Test func codexUsesItsOwnIdleDeadline() async throws {
        let stub = try Stub()
        var settings = AgentHostConfig()
        #expect(settings.codexIdleTimeout == .seconds(600) && settings.idleTimeout == .seconds(60))
        settings.idleTimeout = .milliseconds(10)
        settings.codexIdleTimeout = .milliseconds(500)
        let host = AgentHost(config: settings, launcher: {
            NativeRuntime(storage: AgentSessionStorage(root: stub.root), codex: CodexChat(executable: stub.executable))
        }, configProvider: { config }, toolsProvider: { [] }) { _ in fatalError() }
        for i in 0..<2 {
            let events = await collect(await host.submit(AgentRequest(sessionID: "s", text: "text-\(i)")))
            #expect(finalState(events) == .completed)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await host.launchCount == 1)
        #expect(stub.trace.filter { $0.hasPrefix("start 1 ") }.count == 2)
        for _ in 0..<300 {
            if await host.state == .notRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await host.state == .notRunning)
        await host.shutdown()
    }

    @Test(arguments: ["paused", "disconnect"])
    func aPendingToolSuspendsTheTimerAndCannotReplay(prompt: String) async throws {
        let stub = try Stub()
        let chat = CodexChat(executable: stub.executable, progressTimeout: 0.15)
        let tools: [JSONValue] = [["function":["name":"calendar_create_event"]]]
        let response = try await chat.complete(task: "a", session: "one", config: config,
            messages: [["role":"user","content":.string(prompt)]], tools: tools)
        #expect(response.calls.count == 1)
        try await Task.sleep(for: .milliseconds(300))
        let result: JSONValue = ["role":"tool", "content":"{\"status\":\"completed\"}"]
        func resume() async throws -> NativeCompletion {
            try await chat.complete(task: "a", session: "one", config: config,
                                    messages: [result], tools: tools, continuing: true)
        }
        if prompt == "disconnect" {
            await #expect(throws: LocalAIError.disconnected) { _ = try await resume() }
        } else {
            let answer = try await resume()
            #expect(answer.text == "ok")
        }
        #expect(stub.trace.filter { $0 == "result10" }.count == 1)
        #expect(stub.trace.filter { $0.hasPrefix("start") }.count == 1)
        await chat.shutdown()
    }
}

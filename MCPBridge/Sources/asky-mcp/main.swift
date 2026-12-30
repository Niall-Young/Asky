// asky-mcp: stdio MCP server that forwards to the running Asky app over the local link.
// It never reads system data itself and holds no system permissions; the app decides everything.
import Foundation
import Contracts
import MCPLink

/// Lazily (re)connects so the bridge survives the app starting later or restarting.
final class Link: @unchecked Sendable {
    private let lock = NSLock()
    private let socketPath: String
    private let credential: String

    init(socketPath: String, credential: String) {
        self.socketPath = socketPath
        self.credential = credential
    }

    func with<T>(_ body: (MCPLinkClient) throws -> T) throws -> T {
        try lock.withLock {
            for attempt in 0..<2 {
                do {
                    // Scope the socket to the request, even for long-lived IDE processes.
                    let c = try MCPLinkClient(socketPath: socketPath, credential: credential,
                                              parentInput: STDIN_FILENO, parentOutput: STDOUT_FILENO)
                    return try body(c)
                } catch is CancellationError {
                    exit(0)
                } catch MCPLinkError.closed where attempt == 0 {
                    // Only an incomplete send or a retryable handshake/list can reach here.
                    // A lost tools/call reply is outcomeUnknown and must propagate.
                    continue
                }
            }
            throw MCPLinkError.closed
        }
    }
}

private func forwardSession(_ environment: [String: String]) throws {
    guard let path = environment["ASKY_MCP_SOCKET"], path.hasPrefix("/"),
          let token = environment["ASKY_MCP_CREDENTIAL"], !token.isEmpty else { exit(64) }
    let client = try MCPLinkClient(socketPath: path, credential: token,
                                   parentInput: STDIN_FILENO, parentOutput: STDOUT_FILENO)
    var framer = LineFramer()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return }
        for line in framer.push(Data(buffer.prefix(count)), onOversize: { exit(65) }) {
            let request = try JSONDecoder().decode(JSONValue.self, from: line)
            guard let id = request["id"], id != .null else { continue }
            let response = try client.agentRequest(request)
            guard writeAll(STDOUT_FILENO, try MCPLink.encode(response)) else { return }
        }
    }
}

let env = ProcessInfo.processInfo.environment
if CommandLine.arguments.dropFirst() == ["--agent-session"] {
    signal(SIGPIPE, SIG_IGN)
    do { try forwardSession(env) } catch { exit(1) }
    exit(0)
}
guard let credential = (env["ASKY_MCP_CREDENTIAL"] ?? env["KULAHERE_MCP_CREDENTIAL"]), !credential.isEmpty else {
    FileHandle.standardError.write(Data((CoreLocalization.text("asky-mcp：未设置 ASKY_MCP_CREDENTIAL。请在 Asky › 设置 › 智能配置中创建实例。") + "\n").utf8))
    exit(64)
}
signal(SIGPIPE, SIG_IGN)
let link = Link(socketPath: env["ASKY_MCP_SOCKET"] ?? env["KULAHERE_MCP_SOCKET"] ?? MCPLink.defaultSocketPath(), credential: credential)
let appURL = Bundle.main.executableURL?.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let version = appURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
let server = MCPStdioServer(
    version: version ?? "0.1.0",
    instructions: CoreLocalization.text("Asky MCP 采用渐进式工具暴露：请先调用 asky_discover_tools 按数据源或关键词发现已授权工具与参数定义，再通过 asky_call_tool 执行"),
    listTools: { try link.with { try $0.listTools() } },
    callTool: { tool, args in try link.with { try $0.call(tool: tool, arguments: args) } },
    listResources: { try link.with { try $0.listResources() } },
    readResource: { uri in try link.with { try $0.readResource(uri: uri) } }
)

var framer = LineFramer()
var buf = [UInt8](repeating: 0, count: 64 * 1024)
while true {
    let n = read(STDIN_FILENO, &buf, buf.count)
    if n < 0, errno == EINTR { continue }
    guard n > 0 else { break }
    let lines = framer.push(Data(buf[0..<n])) {
        let error = #"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Request exceeds frame size limit"}}"#
        if !writeAll(STDOUT_FILENO, Data((error + "\n").utf8)) { exit(0) }
    }
    for line in lines {
        if let out = server.handle(line), !writeAll(STDOUT_FILENO, out) { exit(0) }
    }
}

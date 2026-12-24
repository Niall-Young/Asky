import Contracts
import Foundation
import LocalStore
import Testing
@testable import ToolService

// Each case owns a real Python server. Avoid launching every fixture at once during the package suite.
@Suite(.serialized)
struct ExternalMCPOAuthTests {
    private struct Fixture: Sendable {
        let manager: ExternalMCPManager
        let secrets: InMemoryExternalMCPSecretStore
        let store: LocalStore
        let config: ExternalMCPServerConfig
        let log: URL
        var id: String { config.id }
        var requests: [String] {
            (try? String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")) ?? []
        }

        func authorize() async throws {
            try await manager.authorizeOAuth(id: id) { url in
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let (body, response) = try await session.data(from: url)
                #expect((response as? HTTPURLResponse)?.statusCode == 200)
                #expect(String(decoding: body, as: UTF8.self).contains(CoreLocalization.text("授权已完成，可以关闭此页面返回 Asky")))
            }
        }

        func read() async throws -> AdapterOutput {
            let adapter = await manager.adapter(named: "mcp_mock__read", origin: .agent(sessionID: "test"))
            return try await #require(adapter).execute([:])
        }

        func needsAuthorization() async -> Bool {
            if case .needsAuthorization = await manager.snapshot().statuses[id] { return true }
            return false
        }
    }

    private func withServer(_ mode: String, run: @Sendable (Fixture) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let port = root.appendingPathComponent("port"), log = root.appendingPathComponent("requests")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", Self.mock, mode, port.path, log.path]
        let (exited, signal) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in signal.finish() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        for _ in 0..<250 where !FileManager.default.fileExists(atPath: port.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let number = try String(contentsOf: port, encoding: .utf8)
        let store = try LocalStore(inMemoryWithRoot: root)
        let secrets = InMemoryExternalMCPSecretStore()
        let manager = ExternalMCPManager(store: store, secrets: secrets)
        let url = "http://127.0.0.1:\(number)/mcp"
        var entry = ParsedExternalMCPServer(config: .init(name: "mock", kind: .remote, url: url))
        if mode == "static" {
            let json = #"{"name":"mock","url":"\#(url)","oauth":{"clientId":"static","clientSecret":"static-secret","scopes":["custom"]}}"#
            entry = try #require(ExternalMCPConfigJSON.parse(json).first)
        }
        try await manager.save([entry])
        let fixture = Fixture(manager: manager, secrets: secrets, store: store, config: entry.config, log: log)
        #expect(await fixture.needsAuthorization())
        do { try await run(fixture) }
        catch { await manager.disconnectAll(); throw error }
        await manager.disconnectAll()
        if process.isRunning { process.terminate() }
        try await withTimeout(.seconds(5)) {
            for await _ in exited {}
        }
    }

    @Test func challengeAndCompatibility() throws {
        let challenge = MCPBearerChallenge(#"Basic realm="one,two", bEaReR resource_metadata = "https://test.test/meta", scope="read write", error=invalid_token, error_description="expired, \"retry\"", Digest realm="other""#)
        #expect(challenge.resourceMetadata == "https://test.test/meta")
        #expect(challenge.scope == "read write")
        #expect(challenge.error == "invalid_token")
        #expect(challenge.errorDescription == #"expired, "retry""#)
        let old = #"{"id":"x","name":"old","kind":"remote","url":"https://test.test","enabled":true,"command":"","args":[],"headerKeys":[],"envKeys":[]}"#
        #expect(try JSONDecoder().decode(ExternalMCPServerConfig.self, from: Data(old.utf8)).oauth == nil)
        let secrets = try JSONDecoder().decode(ExternalMCPServerSecrets.self, from: Data(#"{"headers":{},"env":{}}"#.utf8))
        #expect(secrets.isEmpty)
        #expect(secrets.oauth == nil)
        for address in ["http://example.com", "http://localhost.example.com", "https://user@example.com", "file:///tmp/token"] {
            #expect(throws: ToolError.self) { try ExternalMCPOAuthClient.endpoint(address) }
        }
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            _ = try ExternalMCPOAuthClient.endpoint("http://\(host):8080/test")
        }
        #expect(try ExternalMCPOAuthClient.resource("HTTPS://EXAMPLE.COM:443/mcp?query=secret").absoluteString == "https://example.com/mcp")
        #expect(ExternalMCPOAuthClient.registrationAuthMethod(nil) == "none")
        #expect(ExternalMCPOAuthClient.registrationAuthMethod([]) == "none")
        #expect(ExternalMCPOAuthClient.registrationAuthMethod(["client_secret_basic", "client_secret_post", "none"]) == "none")
        #expect(ExternalMCPOAuthClient.registrationAuthMethod(["client_secret_basic", "client_secret_post"]) == "client_secret_basic")
        #expect(ExternalMCPOAuthClient.registrationAuthMethod(["client_secret_post"]) == "client_secret_post")
        #expect(ExternalMCPOAuthClient.registrationAuthMethod(["private_key_jwt"]) == nil)
    }

    @Test func stepUpForbiddenBearerTriggersAuthorization() async throws {
        try await withServer("step-up") { f in
            try await f.authorize()
            #expect(await f.manager.hasOAuthCredential(id: f.id))
            #expect(await f.manager.definitions().map(\.name) == ["mcp_mock__read"])
        }
    }

    @Test func confidentialDCRWithBasicAuth() async throws {
        try await withServer("basic") { f in
            try await f.authorize()
            #expect(await f.manager.hasOAuthCredential(id: f.id))
            #expect(await f.manager.definitions().map(\.name) == ["mcp_mock__read"])
            #expect(try await f.read().output["content"] == ["ok"])
        }
    }

    @Test func toolPreferencesSurviveOAuthEdits() async throws {
        try await withServer("normal") { f in
            try await f.authorize()
            try await f.manager.setToolEnabled(false, remoteName: "read", serverID: f.id)
            let saved = try await f.manager.server(id: f.id)
            let json = try ExternalMCPConfigJSON.serialize([saved])
            try await f.manager.save(ExternalMCPConfigJSON.parse(json), replacing: f.id)
            #expect(await f.manager.hasOAuthCredential(id: f.id))
            #expect(await f.manager.definitions().isEmpty)
            let reloaded = ExternalMCPManager(store: f.store, secrets: f.secrets)
            let restored = try await reloaded.server(id: f.id)
            #expect(restored.config.disabledTools == ["read"])
            #expect(restored.secrets.oauth == saved.secrets.oauth)
            try await f.manager.clearOAuth(id: f.id)
            #expect(await f.manager.snapshot().challengedIDs.contains(f.id))
            try await f.authorize()
            #expect(await f.manager.definitions().isEmpty)
            try await f.manager.setToolEnabled(true, remoteName: "read", serverID: f.id)
            #expect(await f.manager.definitions().count == 1)
        }
    }

    @Test func fullLifecycle() async throws {
        try await withServer("normal") { f in
            try await f.authorize()
            #expect(await f.manager.hasOAuthCredential(id: f.id))
            #expect(await f.manager.definitions().map(\.name) == ["mcp_mock__read"])
            #expect(try await f.read().output["content"] == ["ok"])
            let stored = try #require(f.secrets.load()[f.id])
            #expect(!stored.isEmpty)
            let catalog = try ExternalMCPManager.tools([["name": "read", "description": "access-A refresh-A dcr-secret"]],
                                                       server: f.config, secrets: stored)
            #expect(catalog.first?.description == "••• ••• •••")
            #expect(stored.oauth?.scope == "read write")
            #expect(stored.oauth?.resource.absoluteString == f.config.url)
            #expect(stored.oauth?.expiresAt?.timeIntervalSinceNow ?? 0 > 3000)
            #expect(stored.redacting("access-A refresh-A dcr-secret") == "••• ••• •••")
            #expect(try JSONDecoder().decode(ExternalMCPServerSecrets.self, from: JSONEncoder().encode(stored)) == stored)
            let settings = try #require(f.store.setting(ExternalMCPManager.settingsKey))
            let exported = try ExternalMCPConfigJSON.serialize([try await f.manager.server(id: f.id)])
            for secret in ["access-A", "refresh-A", "dcr-secret"] {
                #expect(!settings.contains(secret))
                #expect(!exported.contains(secret))
            }
            #expect(f.requests.contains("GET /metadata"))
            #expect(f.requests.contains("POST /register"))
            let reloaded = ExternalMCPManager(store: f.store, secrets: f.secrets)
            await reloaded.connectAllEnabled()
            #expect(await reloaded.definitions().count == 1)
            await reloaded.disconnectAll()
            try await f.manager.clearOAuth(id: f.id)
            #expect(!(await f.manager.hasOAuthCredential(id: f.id)))
            #expect(f.secrets.load().isEmpty)
            #expect(await f.manager.definitions().isEmpty)
            #expect(await f.manager.snapshot().statuses[f.id] == .disconnected)
            await f.manager.reconnect(id: f.id)
            try await f.authorize()
            #expect(f.secrets.load()[f.id]?.oauth != nil)
            try await f.manager.delete(id: f.id)
            #expect(f.secrets.load().isEmpty)
            #expect(await f.manager.snapshot().servers.isEmpty)
        }
    }

    @Test(arguments: ["expired", "initialize", "notifications/initialized", "tools/list", "tools/call", "legacy", "failure", "twice", "retain"])
    func refreshAndRetry(_ mode: String) async throws {
        try await withServer(mode) { f in
            try await f.authorize()
            if mode == "failure" || mode == "twice" {
                await #expect(throws: ToolError.self) { try await f.read() }
                #expect(await f.needsAuthorization())
                #expect(await f.manager.definitions().isEmpty)
            } else {
                #expect(try await f.read().output["content"] == ["ok •••"])
                let saved = f.secrets.load()[f.id]?.oauth
                #expect(saved?.accessToken == "access-B")
                #expect(saved?.refreshToken == (mode == "retain" ? "refresh-A" : "refresh-B"))
                #expect(saved?.scope == "read write")
            }
            #expect(f.requests.filter { $0 == "refresh" }.count == 1)
        }
    }

    @Test func singleFlightAndStaticHeaderPrecedence() async throws {
        try await withServer("normal") { f in
            try await f.authorize()
            try await withThrowingTaskGroup(of: String?.self) { group in
                for _ in 0..<12 {
                    group.addTask { try await f.manager.oauthCredential(id: f.id, rejected: "access-A")?.accessToken }
                }
                for try await token in group { #expect(token == "access-B") }
            }
            var entry = try await f.manager.server(id: f.id)
            entry.secrets.headers["aUtHoRiZaTiOn"] = "Bearer manual"
            try await f.manager.save([entry], replacing: f.id)
            #expect(f.requests.contains("manual"))
            #expect(f.requests.filter { $0 == "refresh" }.count == 1)
            try await f.manager.clearOAuth(id: f.id)
            #expect(f.secrets.load()[f.id] == .init(headers: entry.secrets.headers))
        }
    }

    @Test func clearDuringRefreshCannotRestoreTokens() async throws {
        try await withServer("delayed") { f in
            try await f.authorize()
            let refresh = Task { try await f.manager.oauthCredential(id: f.id, rejected: "access-A") }
            for _ in 0..<250 where !f.requests.contains("refresh") {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(f.requests.contains("refresh"))
            try await f.manager.clearOAuth(id: f.id)
            await #expect(throws: CancellationError.self) { try await refresh.value }
            #expect(f.secrets.load().isEmpty)
            #expect(await f.manager.snapshot().statuses[f.id] == .disconnected)
        }
    }

    @Test func staticClientAndOIDCFallback() async throws {
        try await withServer("static") { f in
            try await f.authorize()
            #expect(await f.manager.definitions().count == 1)
            #expect(f.requests.contains("GET /.well-known/oauth-protected-resource/mcp"))
            #expect(f.requests.contains("GET /.well-known/oauth-protected-resource"))
            #expect(f.requests.contains("GET /tenant/.well-known/openid-configuration"))
            #expect(!f.requests.contains("POST /register"))
            #expect(f.secrets.load()[f.id]?.oauth?.scope == "custom")
            #expect(f.store.setting(ExternalMCPManager.settingsKey)?.contains("static-secret") == false)
            var updated = try await f.manager.server(id: f.id)
            updated.config.url += "/other"
            try await f.manager.save([updated], replacing: f.id)
            #expect(f.secrets.load().isEmpty)
            #expect(!f.requests.contains("leaked"))
        }
    }

    @Test func remoteEndpointsRejectLocalTargets() throws {
        let remote = try ExternalMCPOAuthClient.resource("https://remote.example/mcp")
        for target in ["http://127.0.0.1:8080/meta", "https://localhost/token", "https://[::1]/authorize",
                       "https://169.254.169.254", "https://192.168.1.1/register", "https://host.local",
                       "https://[fd00::1]", "https://[fe80::1]"] {
            #expect(throws: ToolError.self) { try ExternalMCPOAuthClient.endpoint(target, server: remote) }
        }
        _ = try ExternalMCPOAuthClient.endpoint("https://login.example/authorize", server: remote)
        _ = try ExternalMCPOAuthClient.endpoint("http://localhost/token", server: URL(string: "https://10.0.0.1"))
    }

    @Test func probesDoNotConsumeCallback() async throws {
        try await withServer("normal") { f in
            try await f.manager.authorizeOAuth(id: f.id) { url in
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                let redirect = try #require(query?.first { $0.name == "redirect_uri" }?.value)
                for path in ["/favicon.ico", "/callback", "/callback?state=invalid&code=probe"] {
                    let probe = try #require(URL(string: path, relativeTo: URL(string: redirect)))
                    let (_, response) = try await session.data(from: probe.absoluteURL)
                    #expect((response as? HTTPURLResponse)?.statusCode == 400)
                }
                let (_, response) = try await session.data(from: url)
                #expect((response as? HTTPURLResponse)?.statusCode == 200)
            }
            #expect(await f.manager.hasOAuthCredential(id: f.id))
        }
    }

    @Test(arguments: ["denied", "no-client", "wrong-resource", "no-pkce", "insecure", "redirect"])
    func invalidGrants(_ mode: String) async throws {
        try await withServer(mode) { f in
            do {
                try await f.manager.authorizeOAuth(id: f.id) { url in
                    #expect(mode == "denied")
                    let session = URLSession(configuration: .ephemeral)
                    defer { session.invalidateAndCancel() }
                    let (_, response) = try await session.data(from: url)
                    #expect((response as? HTTPURLResponse)?.statusCode == 400)
                }
                Issue.record("Unexpected authorization")
            } catch let error as ToolError {
                if mode == "no-client" { #expect(error.message.contains("Client ID")) }
            }
            #expect(!f.requests.contains("POST /token"))
            #expect(!f.requests.contains("GET /redirected"))
            #expect(f.secrets.load().isEmpty)
        }
    }

    @Test func cancellationAndTimeout() async throws {
        try await withServer("normal") { f in
            let (started, sink) = AsyncStream<URL>.makeStream()
            let authorization = Task {
                try await f.manager.authorizeOAuth(id: f.id) { url in sink.yield(url) }
            }
            let url = try await withTimeout(.seconds(5)) {
                var iterator = started.makeAsyncIterator()
                return try #require(await iterator.next())
            }
            #expect(await f.manager.snapshot().authorizingIDs.contains(f.id))
            await #expect(throws: CancellationError.self) {
                try await f.manager.authorizeOAuth(id: f.id) { _ in Issue.record("Opened a second browser") }
            }
            let redirect = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "redirect_uri" }?.value)
            await f.manager.cancelOAuth(id: f.id)
            await #expect(throws: CancellationError.self) { try await authorization.value }
            #expect(!(await f.manager.snapshot().authorizingIDs.contains(f.id)))
            #expect(f.secrets.load().isEmpty)
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            await #expect(throws: URLError.self) { try await session.data(from: URL(string: redirect)!) }
            try await f.manager.delete(id: f.id)
            let challenge = MCPBearerChallenge("Bearer resource_metadata=\"\(f.config.url.dropLast(4))/metadata\", scope=\"read write\"")
            do {
                _ = try await ExternalMCPOAuthClient().authorize(.init(config: f.config), challenge: challenge,
                                                                 timeout: .seconds(1)) { _ in }
                Issue.record("Callback did not time out")
            } catch let error as ToolError { #expect(error.code == .timeout) }
        }
    }

    private static let mock = #"""
import base64, hashlib, json, os, queue, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

mode, port, log = sys.argv[1:]
events = queue.Queue()
static = mode == "static"
client = "static" if static else "registered"
redirect, challenge = None, None

def record(line):
    with open(log, "a") as f: f.write(line + "\n")

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def reply(self, status=200, data=None, headers=None):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        for k, v in (headers or {}).items(): self.send_header(k, v)
        self.end_headers()
        if data is not None: self.wfile.write(json.dumps(data).encode())

    def unauthorized(self):
        value = 'Bearer realm="MCP"'
        if not static: value += ', resource_metadata="' + base + '/metadata", scope="read write"'
        status = 403 if mode == "step-up" else 401
        self.reply(status, headers={"WWW-Authenticate":'Basic realm="local, test", ' + value})

    def do_GET(self):
        global challenge
        path = urlsplit(self.path).path
        record("GET " + path)
        if path == "/mcp" and mode == "legacy":
            if self.headers.get("Authorization") != "Bearer access-B": return self.unauthorized()
            self.send_response(200)
            self.send_header("Content-Type","text/event-stream")
            self.end_headers()
            self.wfile.write(b"event: endpoint\ndata: /messages\n\n")
            while True: self.wfile.write(events.get())
        assert not self.headers.get("Authorization")
        if path == ("/.well-known/oauth-protected-resource" if static else "/metadata"):
            if mode == "redirect": return self.reply(302, headers={"Location":base+"/redirected"})
            return self.reply(data={"resource":base + ("/wrong" if mode == "wrong-resource" else "/mcp"),
                                    "authorization_servers":[base+"/tenant"], "scopes_supported":["default"]})
        if path == ("/tenant/.well-known/openid-configuration" if static else "/.well-known/oauth-authorization-server/tenant"):
            data = {"issuer":base+"/tenant", "authorization_endpoint":base+"/authorize",
                    "token_endpoint":"http://example.invalid/token" if mode == "insecure" else base+"/token",
                    "code_challenge_methods_supported":["plain" if mode == "no-pkce" else "S256"]}
            if mode == "basic": data["token_endpoint_auth_methods_supported"] = ["client_secret_basic", "client_secret_post"]
            if mode != "no-client": data["registration_endpoint"] = base+"/register"
            return self.reply(data=data)
        if path == "/authorize":
            p = parse_qs(urlsplit(self.path).query, strict_parsing=True)
            assert p["client_id"] == [client] and p["response_type"] == ["code"]
            assert p["scope"] == ["custom" if static else "read write"]
            assert p["resource"] == [base+"/mcp"] and p["code_challenge_method"] == ["S256"]
            assert p["redirect_uri"][0].startswith("http://127.0.0.1:") and p["redirect_uri"][0].endswith("/callback")
            assert static or p["redirect_uri"] == [redirect]
            challenge = p["code_challenge"][0]
            assert len(challenge) == 43 and len(p["state"][0]) == 43 and p["state"][0] != challenge
            params = {"state":p["state"][0]}
            if mode == "denied": params["error"] = "access_denied"
            else: params["code"] = "a+b&c=1"
            return self.reply(302, headers={"Location":p["redirect_uri"][0]+"?"+urlencode(params)})
        self.reply(404)

    def do_POST(self):
        global redirect
        record("POST " + self.path)
        body = self.rfile.read(int(self.headers["Content-Length"]))
        auth = self.headers.get("Authorization")
        if self.path == "/register":
            p = json.loads(body)
            expected_method = "client_secret_basic" if mode == "basic" else "none"
            assert not auth and not static and p["client_name"] == "Asky"
            assert p["token_endpoint_auth_method"] == expected_method and p["response_types"] == ["code"]
            assert p["grant_types"] == ["authorization_code","refresh_token"]
            redirect, = p["redirect_uris"]
            reply = {"client_id":client, "client_secret":"dcr-secret"}
            if mode == "basic": reply["token_endpoint_auth_method"] = "client_secret_basic"
            return self.reply(201, reply)
        if self.path == "/token":
            p = parse_qs(body.decode(), strict_parsing=True)
            assert self.headers["Content-Type"] == "application/x-www-form-urlencoded"
            if mode == "basic":
                expected_auth = "Basic " + base64.b64encode((client + ":dcr-secret").encode()).decode()
                assert auth == expected_auth and "client_id" not in p and "client_secret" not in p
            else:
                assert p["client_id"] == [client] and p["client_secret"] == ["static-secret" if static else "dcr-secret"]
            assert p["resource"] == [base+"/mcp"]
            if p["grant_type"] == ["authorization_code"]:
                assert p["code"] == ["a+b&c=1"] and (static or p["redirect_uri"] == [redirect])
                verifier = p["code_verifier"][0]
                assert len(verifier) == 43 and "=" not in verifier
                assert base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=") == challenge
                return self.reply(data={"access_token":"access-A","refresh_token":"refresh-A","token_type":"Bearer",
                                        "expires_in":0 if mode == "expired" else 3600})
            record("refresh")
            if mode == "failure": return self.reply(400, {"error":"invalid_grant"})
            assert p["grant_type"] == ["refresh_token"] and p["refresh_token"] == ["refresh-A"]
            time.sleep(1 if mode == "delayed" else .05)
            if mode == "retain": return self.reply(data={"access_token":"access-B","expires_in":2000})
            return self.reply(data={"access_token":"access-B","refresh_token":"refresh-B","expires_in":2000})
        if self.path == "/mcp/other":
            if auth: record("leaked")
            return self.unauthorized()
        if mode == "legacy" and self.path == "/mcp": return self.reply(405)
        if not auth: return self.unauthorized()
        if auth == "Bearer manual": record("manual")
        msg = json.loads(body)
        method = msg["method"]
        reject = "tools/call" if mode in ["failure", "twice", "retain"] else mode
        if method == reject and (auth == "Bearer access-A" or mode == "twice"): return self.unauthorized()
        if mode == "expired": assert auth == "Bearer access-B"
        if method == "notifications/initialized": return self.reply(202)
        if method == "initialize": result = {"protocolVersion":"2025-11-25"}
        elif method == "tools/list": result = {"tools":[{"name":"read"}]}
        else: result = {"content":[{"type":"text", "text":"ok access-B" if auth == "Bearer access-B" else "ok"}]}
        rpc = {"jsonrpc":"2.0", "id":msg["id"], "result":result}
        if mode == "legacy":
            events.put(("data: "+json.dumps(rpc)+"\n\n").encode())
            return self.reply(202)
        self.reply(data=rpc)

server = ThreadingHTTPServer(("127.0.0.1",0),Handler)
base = "http://127.0.0.1:" + str(server.server_port)
with open(port + ".tmp", "w") as f: f.write(str(server.server_port))
os.rename(port + ".tmp", port)
server.serve_forever()
"""#
}

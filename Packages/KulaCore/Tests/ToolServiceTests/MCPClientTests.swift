import Foundation
import Testing
import os
@testable import Contracts
@testable import LocalStore
@testable import ToolService

@Suite("MCP Client & OAuth 2.1")
struct MCPClientTests {

    private func tempStore() throws -> (LocalStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "asky-mcp-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try LocalStore(root: dir)
        return (store, dir)
    }

    // MARK: - Naming & Schema Normalization

    @Test("Exposed tool names stay LLM-safe and within 64 characters")
    func exposedToolNaming() {
        let simple = MCPToolNaming.exposedToolName(serverKey: "Figma", toolName: "get_design_context")
        #expect(simple == "mcp_figma__get_design_context")
        #expect(simple.count <= MCPToolNaming.maxExposedLength)

        let longA = MCPToolNaming.exposedToolName(
            serverKey: "enterprise_design_system_server",
            toolName: "very_long_tool_name_for_inspecting_component_tokens_variant_alpha"
        )
        let longB = MCPToolNaming.exposedToolName(
            serverKey: "enterprise_design_system_server",
            toolName: "very_long_tool_name_for_inspecting_component_tokens_variant_beta"
        )
        #expect(longA.count <= MCPToolNaming.maxExposedLength)
        #expect(longB.count <= MCPToolNaming.maxExposedLength)
        #expect(longA != longB)

        let unicode = MCPToolNaming.sanitizeKey("设计系统")
        #expect(unicode.hasPrefix("server_"))
    }

    @Test("Schema normalization enforces object root and cleans nested $schema / missing array items")
    func schemaNormalization() {
        let raw: JSONValue = [
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "properties": [
                "tags": ["type": "array"],
                "nested": ["$schema": "draft", "type": "string"],
            ],
        ]
        let normalized = MCPToolNaming.normalizeInputSchema(raw)
        #expect(normalized["$schema"] == nil)
        #expect(normalized["type"] == "object")
        #expect(normalized["properties"]?["tags"]?["items"] == [:])
        #expect(normalized["properties"]?["nested"]?["$schema"] == nil)
    }

    // MARK: - Config Importer

    @Test("Imports mcpServers, servers, sse hint, and extracts OAuth clientSecret separately")
    func configImporterFormats() throws {
        let snippet = """
        ```json
        {
          "mcpServers": {
            "figma": {
              "url": "https://mcp.figma.com/mcp",
              "oauth": {
                "clientId": "custom-client",
                "clientSecret": "super-secret-value",
                "scopes": ["mcp:connect"],
                "callbackPort": 19876
              }
            },
            "legacy-sse": {
              "type": "sse",
              "url": "https://example.com/events"
            },
            "fs": {
              "command": "npx",
              "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp/demo"],
              "env": { "LOG_LEVEL": "debug" }
            }
          }
        }
        ```
        """
        let imported = try MCPConfigImporter.parseWithSecrets(snippet)
        #expect(imported.count == 3)

        let figma = try #require(imported.first { $0.config.name == "figma" })
        #expect(figma.config.transport == .http)
        #expect(figma.config.url == "https://mcp.figma.com/mcp")
        #expect(figma.config.preferLegacySSE == false)
        #expect(figma.config.oauthConfig.clientID == "custom-client")
        #expect(figma.config.oauthConfig.hasClientSecret == true)
        #expect(figma.config.oauthConfig.scopes == ["mcp:connect"])
        #expect(figma.config.oauthConfig.callbackPort == 19876)
        #expect(figma.oauthClientSecret == "super-secret-value")

        let sse = try #require(imported.first { $0.config.name == "legacy-sse" })
        #expect(sse.config.transport == .http)
        #expect(sse.config.preferLegacySSE == true)

        let fs = try #require(imported.first { $0.config.name == "fs" })
        #expect(fs.config.transport == .stdio)
        #expect(fs.config.command == "npx")
        #expect(fs.config.arguments == ["-y", "@modelcontextprotocol/server-filesystem", "/tmp/demo"])
        #expect(fs.config.environment["LOG_LEVEL"] == "debug")
    }

    @Test("Splits and formats shell-style arguments with quotes")
    func argumentSplittingAndFormatting() {
        let args = MCPConfigImporter.splitArguments(#"-y @scope/pkg "path with spaces/file.txt" 'single quoted'"#)
        #expect(args == ["-y", "@scope/pkg", "path with spaces/file.txt", "single quoted"])
        let roundTrip = MCPConfigImporter.splitArguments(MCPConfigImporter.formatArguments(args))
        #expect(roundTrip == args)
    }

    // MARK: - WWW-Authenticate & PKCE

    @Test("Parses Figma WWW-Authenticate Bearer challenge header accurately")
    func parseFigmaWWWAuthenticate() throws {
        let header = #"Bearer resource_metadata="https://mcp.figma.com/.well-known/oauth-protected-resource",scope="mcp:connect",authorization_uri="https://api.figma.com/.well-known/oauth-authorization-server""#
        let parsed = try #require(WWWAuthenticateChallenge.parse(header))
        #expect(parsed.resourceMetadataURL?.absoluteString == "https://mcp.figma.com/.well-known/oauth-protected-resource")
        #expect(parsed.authorizationURI?.absoluteString == "https://api.figma.com/.well-known/oauth-authorization-server")
        #expect(parsed.scope == "mcp:connect")

        let multiScheme = #"Basic realm="fallback", Bearer error="insufficient_scope", scope="read write", error_description="Need write scope""#
        let parsedMulti = try #require(WWWAuthenticateChallenge.parse(multiScheme))
        #expect(parsedMulti.error == "insufficient_scope")
        #expect(parsedMulti.scope == "read write")
        #expect(parsedMulti.errorDescription == "Need write scope")
    }

    @Test("PKCE S256 verifier and challenge conform to RFC 7636")
    func pkceGeneration() {
        let pair = MCPOAuthPKCE.generatePair()
        #expect(pair.method == "S256")
        #expect(pair.verifier.count >= 43 && pair.verifier.count <= 128)
        #expect(!pair.verifier.contains("+") && !pair.verifier.contains("/") && !pair.verifier.contains("="))
        #expect(pair.challenge == MCPOAuthPKCE.challengeS256(for: pair.verifier))
        // RFC 7636 Appendix B test vector
        let rfcChallenge = MCPOAuthPKCE.challengeS256(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(rfcChallenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    // MARK: - Full End-to-End OAuth 2.1 + Streamable HTTP + Refresh + Revocation

    @Test("End-to-end OAuth 2.1 login: 401 discovery -> DCR -> PKCE loopback -> token exchange -> tool sync & call -> refresh -> sign out")
    func endToEndOAuthFlow() async throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = MCPInMemorySecretStore()
        let state = OAuthMockServerState()

        let mockSession = makeMockURLSession { request in
            try state.handle(request)
        }

        let capturedAuthURL = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let oauth = MCPOAuthCoordinator(
            secrets: secrets,
            session: mockSession,
            browserOpener: { authURL in
                capturedAuthURL.withLock { $0 = authURL }
                // Simulate browser completing login and redirecting to loopback callback.
                guard let comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false),
                      let redirectRaw = comps.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
                      let stateVal = comps.queryItems?.first(where: { $0.name == "state" })?.value,
                      let challenge = comps.queryItems?.first(where: { $0.name == "code_challenge" })?.value,
                      let resource = comps.queryItems?.first(where: { $0.name == "resource" })?.value else {
                    return false
                }
                state.recordAuthorization(code: "code-figma-42", challenge: challenge, resource: resource, redirectURI: redirectRaw)
                var cbComps = URLComponents(string: redirectRaw)!
                cbComps.queryItems = [
                    URLQueryItem(name: "code", value: "code-figma-42"),
                    URLQueryItem(name: "state", value: stateVal),
                    URLQueryItem(name: "iss", value: "https://auth.mock-figma.test"),
                ]
                let cbURL = cbComps.url!
                Task.detached {
                    _ = try? await URLSession.shared.data(from: cbURL)
                }
                return true
            }
        )

        let manager = MCPClientManager(
            store: store,
            oauth: oauth,
            sessionFactory: { config, coordinator in
                try MCPHTTPClientSession(config: config, session: mockSession, oauth: coordinator, requestTimeout: 10)
            }
        )
        defer { Task { await manager.shutdown() } }

        let server = try await manager.add(MCPServerConfig(
            name: "Mock Figma",
            transport: .http,
            url: "https://mcp.mock-figma.test/mcp"
        ))

        // 1. Initial sync without token triggers 401 MCPAuthChallengeError and marks requiresAuth.
        do {
            _ = try await manager.syncTools(server.id)
            Issue.record("Expected MCPAuthChallengeError on unauthenticated sync")
        } catch let authErr as MCPAuthChallengeError {
            #expect(authErr.statusCode == 401)
            #expect(authErr.challenge?.scope == "mcp:connect")
        }
        let afterChallenge = try #require(await manager.server(id: server.id))
        #expect(afterChallenge.requiresAuth == true)
        #expect(afterChallenge.authStatus == .required)

        // 2. Interactive OAuth signIn performs RFC 9728 + RFC 8414 + DCR + PKCE + loopback + token exchange + tools/list.
        let signedIn = try await manager.signIn(server.id, callbackTimeout: 10)
        #expect(signedIn.requiresAuth == false)
        #expect(signedIn.hasOAuthToken == true)
        #expect(signedIn.authStatus == .authorized)
        #expect(signedIn.authScope == "mcp:connect")
        #expect(signedIn.authHasRefreshToken == true)
        #expect(signedIn.cachedTools.count == 2)
        #expect(signedIn.supportsResources == true)
        #expect(signedIn.cachedResources.count == 1)

        // Verify token is in secret store, NOT serialized into SQLite settings JSON.
        let storedJSON = store.setting(MCPClientManager.settingsKey) ?? ""
        #expect(!storedJSON.contains("access-token-v1"))
        #expect(!storedJSON.contains("refresh-token-v1"))
        #expect(!storedJSON.contains("dcr-client-secret"))
        let savedCreds = try #require(await oauth.loadCredentials(for: server.id))
        #expect(savedCreds.accessToken == "access-token-v1")
        #expect(savedCreds.clientSecret == "dcr-client-secret")

        // Verify authorize URL carried RFC 8707 resource & PKCE S256 & scope.
        let authURL = try #require(capturedAuthURL.withLock { $0 })
        let authItems = URLComponents(url: authURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(authItems.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(authItems.first { $0.name == "scope" }?.value == "mcp:connect")
        #expect(authItems.first { $0.name == "resource" }?.value == "https://mcp.mock-figma.test/mcp")

        // 3. Call an authenticated read-only MCP tool + MCP resource read.
        let defs = await manager.definitions()
        #expect(defs.contains { $0.name == "mcp_mock_figma__get_design_context" && $0.effect == .read })
        #expect(defs.contains { $0.name == "mcp_mock_figma__create_frame" && $0.effect == .write && $0.confirmation == .always })
        #expect(defs.contains { $0.name == "mcp_mock_figma__list_resources" && $0.effect == .read })
        #expect(defs.contains { $0.name == "mcp_mock_figma__read_resource" && $0.effect == .read })

        let out = try await manager.invoke(
            serverID: server.id,
            toolName: "get_design_context",
            arguments: ["fileKey": "abc"],
            isReadOnly: true
        )
        #expect(out["text"]?.stringValue?.contains("Frame: Hero") == true)

        let resourceContent = try await manager.invokeReadResource(serverID: server.id, uri: "figma://file/abc")
        #expect(resourceContent["text"]?.stringValue?.contains("Figma Resource Data") == true)

        // 4. Reactive 401 refresh: expire token server-side, next call refreshes silently and succeeds!
        state.expireV1Token()
        let refreshedOut = try await manager.invoke(
            serverID: server.id,
            toolName: "get_design_context",
            arguments: ["fileKey": "abc"],
            isReadOnly: true
        )
        #expect(refreshedOut["text"]?.stringValue?.contains("Frame: Hero") == true)
        #expect(state.refreshCount == 1)
        let credsAfterRefresh = try #require(await oauth.loadCredentials(for: server.id))
        #expect(credsAfterRefresh.accessToken == "access-token-v2")

        // 5. Per-tool disable hides disabled tool from definitions.
        await manager.setToolEnabled(serverID: server.id, toolName: "create_frame", enabled: false)
        let filteredDefs = await manager.definitions()
        #expect(!filteredDefs.contains { $0.name == "mcp_mock_figma__create_frame" })
        #expect(filteredDefs.contains { $0.name == "mcp_mock_figma__get_design_context" })

        // 6. Sign out revokes token and clears Keychain.
        let signedOut = try #require(await manager.signOut(server.id))
        #expect(signedOut.hasOAuthToken == false)
        #expect(signedOut.requiresAuth == true)
        #expect(await oauth.loadCredentials(for: server.id) == nil)
        #expect(state.revokedTokens.contains("refresh-token-v2"))
    }

    @Test("Loopback OAuth server rejects state mismatch (CSRF protection)")
    func loopbackRejectsStateMismatch() async throws {
        let loopback = try MCPOAuthLoopbackServer()
        let redirect = loopback.redirectURI
        let waitTask = Task {
            try await loopback.awaitCallback(
                expectedState: "expected-state-xyz",
                expectedIssuer: "https://issuer.test",
                timeout: 5
            )
        }

        let badURL = URL(string: "\(redirect)?code=abc&state=wrong-state&iss=https://issuer.test")!
        let (_, response) = try await URLSession.shared.data(from: badURL)
        #expect((response as? HTTPURLResponse)?.statusCode == 400)

        do {
            _ = try await waitTask.value
            Issue.record("Expected state mismatch error")
        } catch let err as ToolError {
            #expect(err.code == .permissionDenied)
        }
    }

    @Test("Manual OAuth Client ID and Keychain Client Secret bypass DCR and use client_secret_basic")
    func manualOAuthClientCredentials() async throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = MCPInMemorySecretStore()
        let basicAuthSeen = OSAllocatedUnfairLock<String?>(initialState: nil)
        let dcrCalled = OSAllocatedUnfairLock<Bool>(initialState: false)

        let mockSession = makeMockURLSession { request in
            let path = request.url?.path ?? ""
            let host = request.url?.host ?? ""
            if host == "mcp.manual.test" && path == "/mcp" {
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer manual-tok" {
                    let body = try JSONDecoder().decode(JSONValue.self, from: bodyData(of: request))
                    let id = body["id"] ?? 1
                    let method = body["method"]?.stringValue ?? ""
                    if method == "initialize" {
                        return jsonResponse(for: request.url!, value: [
                            "jsonrpc": "2.0", "id": id,
                            "result": ["protocolVersion": "2025-06-18", "capabilities": [:], "serverInfo": ["name": "ManualMCP"]],
                        ])
                    }
                    if method == "notifications/initialized" {
                        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!)
                    }
                    if method == "tools/list" {
                        return jsonResponse(for: request.url!, value: [
                            "jsonrpc": "2.0", "id": id,
                            "result": ["tools": [["name": "ping_tool", "description": "Ping", "annotations": ["readOnlyHint": true]]]],
                        ])
                    }
                }
                return (Data("Unauthorized".utf8), HTTPURLResponse(
                    url: request.url!, statusCode: 401, httpVersion: nil,
                    headerFields: ["WWW-Authenticate": #"Bearer resource_metadata="https://mcp.manual.test/.well-known/oauth-protected-resource""#]
                )!)
            }
            if path == "/.well-known/oauth-protected-resource" {
                return jsonResponse(for: request.url!, value: [
                    "resource": "https://mcp.manual.test/mcp",
                    "authorization_servers": ["https://auth.manual.test"],
                ])
            }
            if host == "auth.manual.test" && path == "/.well-known/oauth-authorization-server" {
                return jsonResponse(for: request.url!, value: [
                    "issuer": "https://auth.manual.test",
                    "authorization_endpoint": "https://auth.manual.test/authorize",
                    "token_endpoint": "https://auth.manual.test/token",
                    "registration_endpoint": "https://auth.manual.test/register",
                    "token_endpoint_auth_methods_supported": ["client_secret_basic"],
                ])
            }
            if path == "/register" {
                dcrCalled.withLock { $0 = true }
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            if host == "auth.manual.test" && path == "/token" {
                basicAuthSeen.withLock { $0 = request.value(forHTTPHeaderField: "Authorization") }
                return jsonResponse(for: request.url!, value: [
                    "access_token": "manual-tok",
                    "token_type": "Bearer",
                    "expires_in": 3600,
                ])
            }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let oauth = MCPOAuthCoordinator(
            secrets: secrets,
            session: mockSession,
            browserOpener: { url in
                guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      let redirectRaw = comps.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
                      let stateVal = comps.queryItems?.first(where: { $0.name == "state" })?.value else {
                    return false
                }
                let cbURL = URL(string: "\(redirectRaw)?code=manual-code&state=\(stateVal)")!
                Task.detached { _ = try? await URLSession.shared.data(from: cbURL) }
                return true
            }
        )

        let manager = MCPClientManager(
            store: store,
            oauth: oauth,
            sessionFactory: { config, coordinator in
                try MCPHTTPClientSession(config: config, session: mockSession, oauth: coordinator, requestTimeout: 10)
            }
        )
        defer { Task { await manager.shutdown() } }

        let server = try await manager.add(
            MCPServerConfig(
                name: "Manual OAuth",
                transport: .http,
                url: "https://mcp.manual.test/mcp",
                oauthConfig: MCPOAuthConfig(clientID: "my-client-id", scopes: ["custom:read"])
            ),
            oauthClientSecret: "my-client-secret"
        )

        let synced = try await manager.signIn(server.id, callbackTimeout: 10)
        #expect(synced.cachedTools.count == 1)
        #expect(dcrCalled.withLock { $0 } == false)
        let expectedBasic = "Basic " + Data("my-client-id:my-client-secret".utf8).base64EncodedString()
        #expect(basicAuthSeen.withLock { $0 } == expectedBasic)
    }

    // MARK: - Live Stdio Transport + ToolService Approval

    @Test("Live stdio MCP process handles ping, roots/list, pagination, tools/call, resources, and ToolService confirmation")
    func liveStdioEndToEnd() async throws {
        let (store, dir) = try tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appending(path: "fake-mcp.py")
        let script = #"""
import json, sys

for raw in sys.stdin:
    line = raw.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method == "notifications/initialized":
        continue
    if method == "initialize":
        # Send a server-initiated ping and roots/list before answering initialize!
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": "srv-ping", "method": "ping"}) + "\n")
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": "srv-roots", "method": "roots/list"}) + "\n")
        sys.stdout.flush()
        # Consume the two replies
        _ = sys.stdin.readline()
        _ = sys.stdin.readline()
        resp = {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": "2025-06-18",
                "capabilities": {"tools": {}, "resources": {}},
                "serverInfo": {"name": "PyTestMCP", "version": "1.2.3"},
                "instructions": "Use echo_read for safe reads."
            }
        }
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()
    elif method == "tools/list":
        cursor = (msg.get("params") or {}).get("cursor")
        if cursor is None:
            resp = {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "tools": [{
                        "name": "echo_read",
                        "description": "Echo safely",
                        "inputSchema": {"type": "object", "properties": {"msg": {"type": "string"}}},
                        "annotations": {"readOnlyHint": True}
                    }],
                    "nextCursor": "page-2"
                }
            }
        else:
            resp = {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "tools": [{
                        "name": "mutate_item",
                        "description": "Mutates external state",
                        "inputSchema": {"type": "object", "properties": {"title": {"type": "string"}}},
                        "annotations": {"readOnlyHint": False, "destructiveHint": True}
                    }]
                }
            }
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()
    elif method == "tools/call":
        params = msg.get("params") or {}
        name = params.get("name")
        args = params.get("arguments") or {}
        resp = {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "content": [{"type": "text", "text": f"{name}:{args.get('msg') or args.get('title') or ''}"}],
                "isError": False
            }
        }
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()
    elif method == "resources/list":
        resp = {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {"resources": [{"uri": "demo://hello", "name": "Hello Doc", "mimeType": "text/plain"}]}
        }
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()
    elif method == "resources/read":
        resp = {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {"contents": [{"uri": "demo://hello", "text": "Hello from MCP resource"}]}
        }
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()
"""#
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let confirmationsSeen = OSAllocatedUnfairLock<[String]>(initialState: [])
        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [.mcp], approvalMode: .autoReview) },
            presenter: { req in
                confirmationsSeen.withLock { $0.append(req.tool) }
                return .approved
            },
            mcpOAuth: MCPOAuthCoordinator(secrets: MCPInMemorySecretStore())
        )
        defer { Task { await service.mcpClients.shutdown() } }

        let added = try await service.mcpClients.add(MCPServerConfig(
            name: "Local Demo",
            transport: .stdio,
            command: "/usr/bin/python3",
            arguments: ["-u", scriptURL.path]
        ))

        let synced = try await service.mcpClients.syncTools(added.id)
        #expect(synced.serverInfoName == "PyTestMCP")
        #expect(synced.cachedTools.count == 2)
        #expect(synced.supportsResources == true)
        #expect(synced.cachedResources.count == 1)
        #expect(await service.mcpClients.guidance().first?.contains("Use echo_read for safe reads.") == true)

        // Read-only tool executes without confirmation.
        let readRes = await service.submit(ActionRequest(
            tool: "mcp_local_demo__echo_read",
            arguments: ["msg": "hi"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(readRes.status == .completed)
        #expect(readRes.output?["text"] == "echo_read:hi")
        #expect(confirmationsSeen.withLock { $0.isEmpty })

        // Write tool requires confirmation and executes when approved.
        let writeRes = await service.submit(ActionRequest(
            tool: "mcp_local_demo__mutate_item",
            arguments: ["title": "Clean up"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(writeRes.status == .completed)
        #expect(writeRes.output?["text"] == "mutate_item:Clean up")
        #expect(confirmationsSeen.withLock { $0 } == ["mcp_local_demo__mutate_item"])

        // Resource read tool works seamlessly.
        let resRead = await service.submit(ActionRequest(
            tool: "mcp_local_demo__read_resource",
            arguments: ["uri": "demo://hello"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(resRead.status == .completed)
        #expect(resRead.output?["text"] == "Hello from MCP resource")

        // External MCP callers must NEVER see MCP client tools (prevents recursion).
        let externalDefs = await service.definitions(for: .mcp(instanceID: "ext"))
        #expect(!externalDefs.contains { $0.source == .mcp })
    }

    // MARK: - Streamable HTTP SSE Response & Legacy SSE Fallback

    @Test("Streamable HTTP parses SSE stream responses and handles session expiry re-init")
    func streamableHTTPSSEAndSessionExpiry() async throws {
        let initCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let expiredOnce = OSAllocatedUnfairLock<Bool>(initialState: false)

        let mockSession = makeMockURLSession { request in
            let body = try JSONDecoder().decode(JSONValue.self, from: bodyData(of: request))
            let method = body["method"]?.stringValue ?? ""
            let id = body["id"] ?? 1
            let sid = request.value(forHTTPHeaderField: "Mcp-Session-Id")

            if method == "initialize" {
                let n = initCount.withLock { $0 += 1; return $0 }
                let sse = "event: message\ndata: " + String(decoding: JSONValue.object([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["protocolVersion": "2025-06-18", "capabilities": [:], "serverInfo": ["name": "StreamSSE"]],
                ]).canonicalData(), as: UTF8.self) + "\n\n"
                return (Data(sse.utf8), HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/event-stream", "Mcp-Session-Id": "sid-\(n)"]
                )!)
            }
            if method == "notifications/initialized" {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!)
            }
            if method == "tools/list" {
                let shouldExpire = expiredOnce.withLock { already -> Bool in
                    if !already && sid == "sid-1" { already = true; return true }
                    return false
                }
                if shouldExpire {
                    return (Data("session expired".utf8), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
                }
                return jsonResponse(for: request.url!, value: [
                    "jsonrpc": "2.0", "id": id,
                    "result": ["tools": [["name": "search", "description": "Search docs", "annotations": ["readOnlyHint": true]]]],
                ])
            }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let cfg = MCPServerConfig(name: "Stream", transport: .http, url: "https://stream.test/mcp")
        let client = try MCPHTTPClientSession(config: cfg, session: mockSession, requestTimeout: 10)
        let info = try await client.initialize()
        #expect(info.serverName == "StreamSSE")
        let tools = try await client.listTools()
        #expect(tools.count == 1)
        #expect(initCount.withLock { $0 } == 2)
        await client.close()
    }
}

// MARK: - Test HTTP Mocking Infrastructure

private final class OAuthMockServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var expectedCode: String?
    private var expectedChallenge: String?
    private var expectedResource: String?
    private var v1Expired = false
    private var _refreshCount = 0
    private var _revokedTokens: [String] = []

    var refreshCount: Int { lock.withLock { _refreshCount } }
    var revokedTokens: [String] { lock.withLock { _revokedTokens } }

    func recordAuthorization(code: String, challenge: String, resource: String, redirectURI: String) {
        lock.withLock {
            expectedCode = code
            expectedChallenge = challenge
            expectedResource = resource
        }
    }

    func expireV1Token() {
        lock.withLock { v1Expired = true }
    }

    func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let host = url.host ?? ""
        let path = url.path

        // Protected Resource Metadata (RFC 9728)
        if host == "mcp.mock-figma.test" && path == "/.well-known/oauth-protected-resource" {
            return jsonResponse(for: url, value: [
                "resource": "https://mcp.mock-figma.test/mcp",
                "authorization_servers": ["https://auth.mock-figma.test"],
                "scopes_supported": ["mcp:connect"],
                "resource_name": "Mock Figma MCP",
            ])
        }

        // Authorization Server Metadata (RFC 8414 — mirrors real Figma metadata!)
        if host == "auth.mock-figma.test" && path == "/.well-known/oauth-authorization-server" {
            return jsonResponse(for: url, value: [
                "issuer": "https://auth.mock-figma.test",
                "authorization_endpoint": "https://auth.mock-figma.test/oauth/mcp",
                "token_endpoint": "https://auth.mock-figma.test/v1/oauth/token",
                "revocation_endpoint": "https://auth.mock-figma.test/v1/oauth/revoke",
                "registration_endpoint": "https://auth.mock-figma.test/v1/oauth/mcp/register",
                "code_challenge_methods_supported": ["S256"],
                "token_endpoint_auth_methods_supported": ["client_secret_basic", "client_secret_post"],
                "scopes_supported": ["mcp:connect"],
            ])
        }

        // Dynamic Client Registration (RFC 7591)
        if host == "auth.mock-figma.test" && path == "/v1/oauth/mcp/register" {
            let body = try JSONDecoder().decode(JSONValue.self, from: bodyData(of: request))
            guard body["client_name"] == "Asky",
                  body["token_endpoint_auth_method"] == "client_secret_post",
                  let redirects = body["redirect_uris"]?.arrayValue,
                  redirects.first?.stringValue?.hasPrefix("http://127.0.0.1:") == true,
                  redirects.first?.stringValue?.hasSuffix("/callback") == true else {
                return (Data("{\"error\":\"invalid_client_metadata\"}".utf8), HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!)
            }
            return jsonResponse(for: url, statusCode: 201, value: [
                "client_id": "dcr-client-id",
                "client_secret": "dcr-client-secret",
                "token_endpoint_auth_method": "client_secret_post",
            ])
        }

        // Token endpoint (authorization_code + refresh_token)
        if host == "auth.mock-figma.test" && path == "/v1/oauth/token" {
            let form = parseForm(bodyData(of: request))
            guard form["client_id"] == "dcr-client-id",
                  form["client_secret"] == "dcr-client-secret" else {
                return (Data("{\"error\":\"invalid_client\"}".utf8), HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!)
            }
            if form["grant_type"] == "authorization_code" {
                let (code, challenge, resource) = lock.withLock { (expectedCode, expectedChallenge, expectedResource) }
                guard form["code"] == code,
                      let verifier = form["code_verifier"],
                      MCPOAuthPKCE.challengeS256(for: verifier) == challenge,
                      form["resource"] == resource else {
                    return (Data("{\"error\":\"invalid_grant\"}".utf8), HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!)
                }
                return jsonResponse(for: url, value: [
                    "access_token": "access-token-v1",
                    "refresh_token": "refresh-token-v1",
                    "token_type": "Bearer",
                    "expires_in": 3600,
                    "scope": "mcp:connect",
                ])
            }
            if form["grant_type"] == "refresh_token" && form["refresh_token"] == "refresh-token-v1" {
                lock.withLock { _refreshCount += 1 }
                return jsonResponse(for: url, value: [
                    "access_token": "access-token-v2",
                    "refresh_token": "refresh-token-v2",
                    "token_type": "Bearer",
                    "expires_in": 3600,
                    "scope": "mcp:connect",
                ])
            }
            return (Data("{\"error\":\"unsupported_grant_type\"}".utf8), HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }

        // Revocation endpoint
        if host == "auth.mock-figma.test" && path == "/v1/oauth/revoke" {
            let form = parseForm(bodyData(of: request))
            if let token = form["token"] {
                lock.withLock { _revokedTokens.append(token) }
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        // Protected MCP endpoint
        if host == "mcp.mock-figma.test" && path == "/mcp" {
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let isV1Expired = lock.withLock { v1Expired }
            let authorized = (auth == "Bearer access-token-v1" && !isV1Expired) || auth == "Bearer access-token-v2"
            guard authorized else {
                return (Data("Unauthorized".utf8), HTTPURLResponse(
                    url: url, statusCode: 401, httpVersion: nil,
                    headerFields: [
                        "WWW-Authenticate": #"Bearer resource_metadata="https://mcp.mock-figma.test/.well-known/oauth-protected-resource",scope="mcp:connect",authorization_uri="https://auth.mock-figma.test/.well-known/oauth-authorization-server""#,
                    ]
                )!)
            }

            if request.httpMethod == "DELETE" {
                return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }

            let body = try JSONDecoder().decode(JSONValue.self, from: bodyData(of: request))
            let method = body["method"]?.stringValue ?? ""
            let id = body["id"] ?? 1
            switch method {
            case "initialize":
                return jsonResponse(for: url, value: [
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "protocolVersion": "2025-06-18",
                        "capabilities": ["tools": [:], "resources": [:]],
                        "serverInfo": ["name": "Figma MCP", "version": "2.0.0"],
                        "instructions": "Use Figma tools to inspect design frames.",
                    ],
                ], extraHeaders: ["Mcp-Session-Id": "figma-sess-1"])
            case "notifications/initialized":
                return (Data(), HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!)
            case "tools/list":
                return jsonResponse(for: url, value: [
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "tools": [
                            [
                                "name": "get_design_context",
                                "description": "Inspect Figma frame layout",
                                "inputSchema": ["type": "object", "properties": ["fileKey": ["type": "string"]]],
                                "annotations": ["readOnlyHint": true],
                            ],
                            [
                                "name": "create_frame",
                                "description": "Create a new canvas frame",
                                "inputSchema": ["type": "object", "properties": ["name": ["type": "string"]]],
                                "annotations": ["readOnlyHint": false],
                            ],
                        ],
                    ],
                ])
            case "tools/call":
                let toolName = body["params"]?["name"]?.stringValue ?? ""
                return jsonResponse(for: url, value: [
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "content": [["type": "text", "text": .string("Tool \(toolName) -> Frame: Hero")]],
                        "isError": false,
                    ],
                ])
            case "resources/list":
                return jsonResponse(for: url, value: [
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "resources": [["uri": "figma://file/abc", "name": "Design File ABC", "mimeType": "application/json"]],
                    ],
                ])
            case "resources/read":
                return jsonResponse(for: url, value: [
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "contents": [["uri": "figma://file/abc", "text": "Figma Resource Data"]],
                    ],
                ])
            default:
                return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
        }

        return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    private static let handlers = OSAllocatedUnfairLock(initialState: [String: Handler]())

    static func register(id: String, handler: @escaping Handler) {
        handlers.withLock { $0[id] = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Mock-Session-ID") ?? ""
        guard let handler = Self.handlers.withLock({ $0[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (data, response) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockURLSession(handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) -> URLSession {
    let id = UUID().uuidString
    MockURLProtocol.register(id: id, handler: handler)
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [MockURLProtocol.self]
    cfg.httpAdditionalHeaders = ["X-Mock-Session-ID": id]
    return URLSession(configuration: cfg)
}

private func bodyData(of request: URLRequest) -> Data {
    if let direct = request.httpBody { return direct }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let n = stream.read(&buffer, maxLength: buffer.count)
        if n <= 0 { break }
        data.append(contentsOf: buffer[0..<n])
    }
    return data
}

private func parseForm(_ data: Data) -> [String: String] {
    let raw = String(decoding: data, as: UTF8.self)
    var comps = URLComponents()
    comps.percentEncodedQuery = raw
    var out: [String: String] = [:]
    for item in comps.queryItems ?? [] {
        out[item.name] = item.value ?? ""
    }
    return out
}

private func jsonResponse(
    for url: URL,
    statusCode: Int = 200,
    value: JSONValue,
    extraHeaders: [String: String] = [:]
) -> (Data, HTTPURLResponse) {
    var headers = ["Content-Type": "application/json"]
    for (k, v) in extraHeaders { headers[k] = v }
    let data = value.canonicalData()
    return (data, HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: headers)!)
}

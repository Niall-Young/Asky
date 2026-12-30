import Foundation

/// A private, revocable stdio server scoped to one model session. No external MCP instance.
public protocol AgentSessionBridge: Sendable {
    var server: JSONValue { get }
    func stop()
}

public typealias AgentToolHandler = @Sendable (String, JSONValue) async -> JSONValue
public typealias AgentBridgeFactory = @Sendable ([JSONValue], @escaping AgentToolHandler) throws -> any AgentSessionBridge

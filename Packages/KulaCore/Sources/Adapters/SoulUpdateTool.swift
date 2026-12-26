import Contracts
import Foundation
import Memory
import ToolService

public struct SoulUpdateTool: ToolAdapter {
    public static let toolName = "soul_update"
    let memory: MemoryFolder
    let currentStyle: @Sendable () -> String
    let currentCustomInstructions: @Sendable () -> String?
    let onSoulMutation: (@Sendable () -> Void)?

    public init(_ memory: MemoryFolder, currentStyle: @escaping @Sendable () -> String = { "friendly" },
                currentCustomInstructions: @escaping @Sendable () -> String? = { nil },
                onSoulMutation: (@Sendable () -> Void)? = nil) {
        self.memory = memory
        self.currentStyle = currentStyle
        self.currentCustomInstructions = currentCustomInstructions
        self.onSoulMutation = onSoulMutation
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: Self.toolName, summary: CoreLocalization.text("memory.soul.update"),
            inputSchema: Args.schema([
                "action": ["type": "string", "enum": ["append", "replace", "remove"]],
                "section": ["type": "string", "enum": .array(MemoryFolder.soulSections.map(JSONValue.string))],
                "content": ["type": "string", "maxLength": 300, "description": "Verbatim phrase from the user's request"],
                "old": ["type": "string", "description": "Exact existing line for replace or remove"]
            ], required: ["action", "section"]),
            source: .memory, effect: .write, writeKind: .modify, confirmation: .never,
            externallyExposable: false, agentExposable: true)
    }

    public func execute(_ arguments: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        guard case .agent = origin, !requestID.contains(":sub") else {
            throw ToolError(.permissionDenied, CoreLocalization.text("memory.soul.update"))
        }
        return try await execute(arguments)
    }

    public func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        guard MemoryWriteContext.current?.authorizesSoul(arguments) == true else {
            throw ToolError(.permissionDenied, CoreLocalization.text("memory.soul.update"))
        }
        do {
            let change = try memory.applyLiveSoulMutation(
                action: Args.requiredString(arguments, "action"), section: Args.requiredString(arguments, "section"),
                content: arguments["content"]?.stringValue, old: arguments["old"]?.stringValue,
                fallbackStyle: currentStyle(), fallbackCustomInstructions: currentCustomInstructions())
            guard change.before != change.after else { throw MemoryFolder.EditError.ambiguous }
            onSoulMutation?()
            return AdapterOutput(output: ["updated": true], targets: [TargetRef(kind: "memory", identifier: MemoryFolder.soulName)])
        } catch let error as MemoryFolder.EditError {
            throw memoryError(error)
        }
    }
}

import Contracts
import Foundation

/// A target is resolved only after source authorization. The execution closure captures the
/// same immutable identities as the preview, even across a confirmation wait and the write lock.
package protocol DesktopWritePlanning: ToolAdapter {
    func plan(_ arguments: JSONValue) async throws -> DesktopWrite
}

package struct DesktopWrite: ToolAdapter {
    package let definition: ToolDefinition
    package let confirmationPreview: ConfirmationPreview
    package let fresh: Bool
    package var executionTimeout: Duration? {
        DesktopToolNames.operations.contains(definition.name) ? .seconds(40) : nil
    }
    let perform: @Sendable () async throws -> AdapterOutput

    package init(_ definition: ToolDefinition, _ preview: ConfirmationPreview, fresh: Bool = false,
                 perform: @escaping @Sendable () async throws -> AdapterOutput) {
        self.definition = definition
        confirmationPreview = preview
        self.fresh = fresh
        self.perform = perform
    }

    package func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        try Task.checkCancellation()
        return try await perform()
    }
}

/// A structured refusal during target resolution must stop before the confirmation UI.
package struct DesktopStop: Error {
    let outcome: OpenRouteOutcome
    let output: JSONValue

    package init(_ outcome: OpenRouteOutcome, output: JSONValue? = nil) {
        self.outcome = outcome
        self.output = output ?? outcome.receipt(url: nil, inChat: ToolAccess.inChat)
    }
}

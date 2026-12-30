import Contracts
import Foundation
import Router
import ToolService

public struct AskyEnableFeatureTool: ToolAdapter {
    let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) { self.config = config }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: AskyFeature.enableTool,
            summary: CoreLocalization.text("经用户确认开启 Asky 功能，可同时打开该功能"),
            inputSchema: Args.schema([
                "feature": ["type": "string", "enum": .array(AskyFeature.allCases.map { .string($0.rawValue) })],
                "thenOpenTarget": Args.stringProp, "thenOpenURL": Args.stringProp
            ], required: ["feature"]),
            source: .launcher, effect: .write, writeKind: .modify, confirmation: .always,
            externallyExposable: false
        )
    }

    private func plan(_ a: JSONValue) throws -> (AskyFeature, String?) {
        let invalid = ToolError(.invalidArguments, CoreLocalization.text("无效或不受支持的 asky:// 路由"))
        guard let feature = AskyFeature(rawValue: try Args.requiredString(a, "feature")) else { throw invalid }
        let target = try Args.string(a["thenOpenTarget"], "thenOpenTarget", required: false)
        let url = try Args.string(a["thenOpenURL"], "thenOpenURL", required: false)
        guard target != nil || url != nil else { return (feature, nil) }
        guard target == nil || url == nil else { throw invalid }
        let raw = try AskyOpenTool(config).resolveURL(url.map { ["url": .string($0)] } ?? ["target": .string(target ?? "")])
        guard case .success(let route) = AskyURLRoute.parse(raw), route.feature == feature else { throw invalid }
        return (feature, raw)
    }

    /// Enabling a feature is always a one-by-one approval, and so is anything it chains into.
    public func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool { true }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let (feature, url) = try plan(a)
        let title = url == nil ? CoreLocalization.format("开启%@", feature.title)
            : CoreLocalization.format("开启并打开%@", feature.title)
        var changes = [url].compactMap { $0 }
        // Show the real chained action, so the approval covers the final effect and not just the switch.
        if let url, case .success(.command(let link)) = AskyURLRoute.parse(url), link.kind == .systemAction,
           let action = DesktopActionPolicy.resolveAction(link.id) {
            changes = [CoreLocalization.text(action.titleKey), CoreLocalization.text(action.detailKey), url]
        }
        return ConfirmationPreview(target: feature.title, changes: changes, title: title)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        throw ToolError(.permissionDenied, CoreLocalization.text("用户未确认，操作未执行"))
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        guard case .agent = origin, let approval = ToolAccess.approvedFeatureRequest,
              approval.requestID == requestID, approval.arguments == a, approval.origin == origin else {
            throw ToolError(.permissionDenied, CoreLocalization.text("用户未确认，操作未执行"))
        }
        let (feature, url) = try plan(a)
        guard let enable = config.enableFeature, url == nil || config.openRoute != nil else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
        }
        try Task.checkCancellation()
        try await enable(feature)
        var outcome = OpenRouteOutcome.completed
        if let url, let handler = config.openRoute {
            outcome = try await ToolAccess.$approvedDestination.withValue(url) {
                try await AskyOpenTool(config).perform(url, handler: handler)
            }
        }
        return AdapterOutput(route: outcome, url: url, enabled: feature)
    }
}

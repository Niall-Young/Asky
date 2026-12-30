import Contracts
import Foundation
import ToolService

public enum CaptureAction: String, CaseIterable, Sendable {
    case area, window, fullScreen, scroll, recent, ocr, pin, askAI
    case pickColor, colors, copyColor, deleteColor

    public var feature: AskyFeature {
        switch self {
        case .pickColor, .colors, .copyColor, .deleteColor: .colorPicker
        default: .screenshot
        }
    }

    var fresh: Bool {
        switch self {
        case .recent, .colors, .pickColor, .copyColor: false
        default: true
        }
    }

    var title: String {
        switch self {
        case .area: CoreLocalization.text("截取选定区域")
        case .window: CoreLocalization.text("截取窗口")
        case .fullScreen: CoreLocalization.text("全屏截图")
        case .scroll: CoreLocalization.text("滚动截长图")
        case .ocr: CoreLocalization.text("识别图片文字并返回给当前对话的模型")
        case .pin: CoreLocalization.text("贴图")
        case .askAI: CoreLocalization.text("将图片添加到当前对话草稿")
        case .pickColor: CoreLocalization.text("取色器")
        case .deleteColor: CoreLocalization.text("删除取色记录")
        case .copyColor: CoreLocalization.text("复制色值")
        case .colors: CoreLocalization.text("取色历史")
        case .recent: CoreLocalization.text("本次对话的截图")
        }
    }

    var keys: Set<String> {
        switch self {
        case .window: ["windowRef"]
        case .ocr, .pin, .askAI: ["source", "captureRef", "itemRef"]
        case .colors: ["query", "limit"]
        case .copyColor: ["colorRef", "format"]
        case .deleteColor: ["colorRef"]
        default: []
        }
    }
}

struct CaptureRequest {
    let action: CaptureAction
    let arguments: JSONValue
    let session: String

    var source: String? { arguments["source"]?.stringValue }
    var usesClipboard: Bool {
        source == "clipboard" || source == "history" || (action == .pin && source == nil && arguments["captureRef"] == nil)
    }

    var denial: OpenRouteOutcome? {
        if let denied = ToolAccess.denial(for: .launcher, feature: action.feature) { return denied }
        if usesClipboard { return ToolAccess.denial(for: .clipboard) }
        if arguments["windowRef"] != nil { return ToolAccess.denial(for: .windowManagement, feature: .windowManagement) }
        return nil
    }

    init(_ a: JSONValue) throws {
        guard case .agent(let id) = ToolAccess.origin, !id.isEmpty else {
            throw ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 以外的调用方开放"))
        }
        let raw = try Args.requiredString(a, "action")
        guard let action = CaptureAction(rawValue: raw) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("未知的动作：%@", raw))
        }
        self.action = action
        arguments = a
        session = id
        func invalid(_ key: String) -> ToolError {
            ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 不适用于动作 %@", key, raw))
        }
        for (key, value) in a.objectValue ?? [:] where key != "action" {
            guard action.keys.contains(key) else { throw invalid(key) }
            if key == "limit" {
                guard let n = value.numberValue, n.rounded() == n, (1...30).contains(n) else { throw invalid(key) }
            } else {
                guard let text = value.stringValue, text.count <= 256,
                      key == "query" || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid(key) }
            }
        }
        if let source, !["clipboard", "history", "recent"].contains(source) { throw invalid("source") }
        if (source == "history") != (a["itemRef"] != nil) { throw invalid("itemRef") }
        if a["captureRef"] != nil && source != nil { throw invalid("captureRef") }
        if action == .deleteColor || action == .copyColor { _ = try Args.requiredString(a, "colorRef") }
        if let format = a["format"]?.stringValue, ScreenColorFormat(rawValue: format) == nil { throw invalid("format") }
    }
}

public struct DesktopCaptureTool: ToolAdapter {
    private let bridge: any CaptureBridge
    public init(_ bridge: any CaptureBridge) { self.bridge = bridge }
    public var executionTimeout: Duration? { .seconds(300) }

    public var definition: ToolDefinition {
        ToolDefinition(name: DesktopToolNames.capture, summary: CoreLocalization.text("屏幕捕获、取色与文字识别"),
            inputSchema: Args.schema([
                "action": ["type": "string", "enum": .array(CaptureAction.allCases.map { .string($0.rawValue) })],
                "windowRef": ["type": "string", "description": "asky_windows.list / window_list → windowRef"],
                "captureRef": ["type": "string", "description": "ocr / pin / askAI"],
                "source": ["type": "string", "enum": ["clipboard", "history", "recent"]],
                "itemRef": ["type": "string", "description": "history → clipboard_search.id"],
                "colorRef": Args.stringProp, "query": Args.stringProp, "limit": Args.intProp,
                "format": ["type": "string", "enum": .array(ScreenColorFormat.allCases.map { .string($0.rawValue) })]
            ], required: ["action"]), source: .launcher, effect: .write, writeKind: .handoff,
            confirmation: .always, externallyExposable: false)
    }

    public func resolvedDefinition(_ a: JSONValue, origin: CallerOrigin) -> ToolDefinition {
        var def = definition
        guard let action = CaptureAction(rawValue: a["action"]?.stringValue ?? "") else { return def }
        if action == .recent || action == .colors {
            def.effect = .read
            def.confirmation = .never
            def.writeKind = nil
        } else if action == .deleteColor {
            def.writeKind = .delete
        } else if !action.fresh {
            def.confirmation = .explicitDirectOtherwiseConfirm
        }
        return def
    }

    public func requiresFreshApproval(_ a: JSONValue) async throws -> Bool {
        CaptureAction(rawValue: a["action"]?.stringValue ?? "")?.fresh ?? true
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let request = try CaptureRequest(a)
        var preview = ConfirmationPreview(target: request.action.title, changes: [], title: request.action.title)
        if let denial = request.denial {
            preview.stopped = denial
        } else if let live = bridge as? DesktopCaptureBridge {
            return await live.preview(request)
        }
        return preview
    }

    public func readback(_ arguments: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let status = output?.output["status"] else { return nil }
        return ["status": status]
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let request = try CaptureRequest(a)
        if let denial = request.denial { return AdapterOutput(route: denial, url: nil) }
        let result = try await bridge.capture(request: a)
        var output = AdapterOutput(output: result)
        switch result["status"]?.stringValue {
        case "completed": break
        case "cancelled": output.routeOutcome = .cancelled
        case "busy": output.routeOutcome = .busy
        case "notFound": output.routeOutcome = .notFound
        case "permissionDenied": output.routeOutcome = .missingPermission(.screenRecording)
        case "featureDisabled": output.routeOutcome = .featureDisabled(request.action.feature)
        case "commandDisabled": output.routeOutcome = .commandDisabled(result["commandID"]?.stringValue ?? "", settingsTab: request.action.feature.settingsTab)
        case "sourceDisabled": output.routeOutcome = .sourceDisabled(.clipboard)
        default: output.routeOutcome = .failed(result["reason"]?.stringValue ?? request.action.title)
        }
        return output
    }
}

import AgentHost
import Contracts
import Foundation
import ToolService

/// HTTP failures do not establish that a model lacks a capability.
enum ModelCapabilityCheck {
    struct Report {
        var capabilities: ModelCapabilities
        var failures: [String]
    }

    typealias Transport = ModelEndpointCapabilityProbe.Transport

    static func run(
        baseURL: URL,
        model: String,
        apiKey: String,
        transport: Transport = { try await ModelHTTPConnection.data(for: $0) }
    ) async -> Report {
        let outcome = await ModelEndpointCapabilityProbe.run(
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            transport: transport
        )
        let failures = [
            (NSLocalizedString("文本", comment: ""), outcome.textFailure),
            (NSLocalizedString("工具调用", comment: ""), outcome.toolsFailure),
            (NSLocalizedString("图像输入", comment: ""), outcome.imageFailure),
        ].compactMap { label, failure in
            failure.map { "\(label)：\(describe($0))" }
        }
        return Report(capabilities: outcome.capabilities, failures: failures)
    }

    private static func describe(_ failure: ModelEndpointCapabilityProbe.ProbeFailure) -> String {
        switch failure {
        case .invalidAddress:
            return CoreLocalization.text("模型 API 地址无效")
        case .invalidResponse:
            return NSLocalizedString("模型服务未返回有效的 HTTP 响应。", comment: "")
        case .http(let statusCode, let safeDetail):
            let hint: String
            switch statusCode {
            case 401: hint = NSLocalizedString("API Key 无效或未通过认证。", comment: "")
            case 402: hint = NSLocalizedString("模型服务账户余额不足，请检查此 API Key 对应的余额或套餐额度。", comment: "")
            case 403: hint = NSLocalizedString("此 API Key 无权访问该模型，请检查模型或套餐权限。", comment: "")
            case 429: hint = NSLocalizedString("模型服务限流或额度受限，请稍后重试。", comment: "")
            default: hint = NSLocalizedString("模型服务拒绝了检查请求。", comment: "")
            }
            return "HTTP \(statusCode)：\(hint)" + (safeDetail.map { " \($0)" } ?? "")
        case .connectionFailed(let message):
            return String(format: NSLocalizedString("连接失败：%@", comment: ""), message)
        }
    }
}

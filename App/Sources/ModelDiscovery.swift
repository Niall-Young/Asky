import AgentHost
import Contracts
import Foundation

enum ModelDiscovery {
    enum Failure: LocalizedError, Equatable {
        case invalidAddress, missingKey, http(Int), invalidResponse, empty

        init(_ failure: ModelEndpointDiscovery.Failure) {
            switch failure {
            case .invalidAddress: self = .invalidAddress
            case .missingKey: self = .missingKey
            case .http(let code): self = .http(code)
            case .invalidResponse: self = .invalidResponse
            case .empty: self = .empty
            }
        }

        var errorDescription: String? {
            switch self {
            case .invalidAddress: CoreLocalization.text("模型 API 地址无效")
            case .missingKey: L10n.text("请填写此服务商的 API Key；切换 API 地址后不能沿用原来的 Key。")
            case .http(401): L10n.text("API Key 无效或未通过认证。")
            case .http(429): L10n.text("模型服务限流或额度受限，请稍后重试。")
            case .http(let code): L10n.text("拉取模型失败") + " (HTTP \(code))"
            case .invalidResponse: L10n.text("拉取模型失败")
            case .empty: L10n.text("供应商未返回可用模型")
            }
        }
    }

    static func fetch(
        address: String,
        apiKey: String,
        transport: ModelEndpointDiscovery.Transport = ModelEndpointDiscovery.send
    ) async throws -> [String] {
        do {
            return try await ModelEndpointDiscovery.fetch(
                address: ModelProviderPreset.normalizedURL(address),
                apiKey: apiKey,
                transport: transport
            )
        } catch let failure as ModelEndpointDiscovery.Failure {
            throw Failure(failure)
        }
    }
}

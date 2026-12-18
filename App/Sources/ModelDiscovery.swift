import Contracts
import Foundation
import ToolService

enum ModelDiscovery {
    enum Failure: LocalizedError, Equatable {
        case invalidAddress, missingKey, http(Int), invalidResponse, empty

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

    static func fetch(address: String, apiKey: String,
                      transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = send) async throws -> [String] {
        guard let chat = try? ModelHTTPConnection.endpoint(ModelProviderPreset.normalizedURL(address)),
              let host = chat.host, !host.isEmpty else { throw Failure.invalidAddress }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.missingKey }
        let url = chat.deletingLastPathComponent().deletingLastPathComponent().appending(path: "models")
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = body["data"] as? [Any] else { throw Failure.invalidResponse }
        let names = ModelSelection.unique(rows.compactMap { ($0 as? [String: Any])?["id"] as? String })
            .filter { $0.count <= 512 && $0.rangeOfCharacter(from: .controlCharacters) == nil && $0 != key }
        guard !names.isEmpty else { throw Failure.empty }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let connection = ModelHTTPConnection(timeouts: .init(stall: 12, total: 20))
        defer { connection.session.finishTasksAndInvalidate() }
        return try await connection.session.data(for: request)
    }
}

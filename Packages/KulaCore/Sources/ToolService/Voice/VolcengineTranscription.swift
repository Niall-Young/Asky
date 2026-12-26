import Foundation

/// Doubao AUC Flash accepts a single inline WAV and reports service status separately from HTTP.
enum VolcengineTranscription {
    static func request(_ profile: VoiceServiceProfile, token: String, wav: Data) throws -> URLRequest {
        guard !profile.resourceID.isEmpty else { throw TranscriptionError.configuration }
        var request = URLRequest(url: profile.url)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if profile.appID.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Api-Key")
        } else {
            request.setValue(profile.appID, forHTTPHeaderField: "X-Api-App-Key")
            request.setValue(token, forHTTPHeaderField: "X-Api-Access-Key")
        }
        request.setValue(profile.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "user": ["uid": "asky"],
            "audio": ["data": wav.base64EncodedString()],
            "request": ["model_name": "bigmodel"]
        ])
        return request
    }

    static func text(_ data: Data, response: HTTPURLResponse) throws -> String {
        switch response.value(forHTTPHeaderField: "X-Api-Status-Code") {
        case "20000000": break
        case "20000003": return ""
        case "45000001": throw TranscriptionError.configuration
        case "45000002", "45000151": throw TranscriptionError.audio
        case "55000031": throw TranscriptionError.rateLimit
        case let code? where code.hasPrefix("550"): throw TranscriptionError.network
        default: throw TranscriptionError.invalidResponse
        }
        struct Response: Decodable {
            struct Result: Decodable { let text: String }
            let result: Result
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw TranscriptionError.invalidResponse
        }
        return response.result.text
    }
}

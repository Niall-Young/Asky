import Foundation

private final class VoiceRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct VoiceTranscriptionClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let transport: Transport
    private let profile: VoiceServiceProfile
    private let provider: VoiceProvider
    private let key: String

    public init(provider: VoiceProvider, profile: VoiceServiceProfile, key: String) throws {
        try self.init(provider: provider, profile: profile, key: key, transport: Self.send)
    }

    init(provider: VoiceProvider, profile: VoiceServiceProfile, key: String, transport: @escaping Transport) throws {
        self.provider = provider
        self.profile = profile
        self.transport = transport
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !self.key.isEmpty, self.key.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw TranscriptionError.credential
        }
    }

    /// A silent synthetic WAV exercises the same credentials, route and model without opening a microphone.
    public func checkConnection() async throws {
        _ = try await recognize(VoiceWAV.silence, probe: true)
    }

    public func transcribe(_ wav: Data) async throws -> String {
        try await recognize(wav, probe: false)
    }

    private func recognize(_ wav: Data, probe: Bool) async throws -> String {
        guard wav.count > 44, wav.count <= VoiceWAV.maxBytes else { throw TranscriptionError.audio }
        let request: URLRequest = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    var request = try provider == .volcengine
                        ? VolcengineTranscription.request(profile, token: key, wav: wav)
                        : OpenAITranscription.request(profile, key: key, wav: wav)
                    request.httpMethod = "POST"
                    request.timeoutInterval = probe ? 15 : 60
                    return request
                })
            }
        }
        try Task.checkCancellation()
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport(request) }
        catch { throw TranscriptionError.network }
        try Task.checkCancellation()
        switch response.statusCode {
        case 200..<300: break
        case 401: throw TranscriptionError.credential
        case 403: throw TranscriptionError.access
        case 400, 404, 422: throw TranscriptionError.configuration
        case 429: throw TranscriptionError.rateLimit
        case 500...599: throw TranscriptionError.network
        default: throw TranscriptionError.invalidResponse
        }
        let raw = try provider == .volcengine ? VolcengineTranscription.text(data, response: response) : OpenAITranscription.text(data)
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard probe || !text.isEmpty else { throw TranscriptionError.noSpeech }
        return text
    }

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 75
        let session = URLSession(configuration: config, delegate: VoiceRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TranscriptionError.invalidResponse }
        return (data, http)
    }
}

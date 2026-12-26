import Foundation
import Testing
@testable import ToolService

struct VoiceTranscriptionTests {
    @Test func modelChoicesMatchRequestAndRecoverFromOldSettings() throws {
        for provider in VoiceProvider.allCases where provider != .custom {
            let url = try #require(URL(string: provider.endpoint))
            #expect(VoiceProvider.inferred(from: url) == provider)
            #expect(provider.modelPresets.first == provider.defaultModel)
            for model in provider.modelPresets + ["", "obsolete-model"] {
                let profile = try VoiceServiceProfile.existing(baseURL: url, model: model)
                #expect(profile.url == url)
                #expect(profile.model == (provider.modelPresets.contains(model) ? model : provider.defaultModel))
            }
        }
        let flashURL = try #require(URL(string: "https://openspeech.bytedance.com"))
        let flash = try VoiceServiceProfile.existing(baseURL: flashURL, model: "whisper-1")
        #expect(flash.url.absoluteString == VoiceProvider.volcengine.endpoint)
        #expect(flash.resourceID == VoiceServiceProfile.flashResource)
        let custom = try #require(URL(string: "https://voice.example.org/v1"))
        #expect(VoiceProvider.custom.modelPresets.isEmpty)
        #expect(try VoiceServiceProfile.existing(baseURL: custom, model: "private/asr").model == "private/asr")
    }

    @Test func waveHeaderAndResampling() throws {
        for rate in [16_000, 44_100, 48_000] {
            let samples = (0..<rate).map { Float(sin(Double($0) * 440 * 2 * .pi / Double(rate)) * 0.5) }
            let wav = try VoiceWAV.encode(mono: samples, sampleRate: Double(rate))
            #expect(wav.count == 32_044)
            #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
            #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
            #expect(Array(wav[20..<28]) == [1, 0, 1, 0, 128, 62, 0, 0])
            #expect(Array(wav[32..<36]) == [2, 0, 16, 0])
            #expect(Array(wav[40..<44]) == [0, 125, 0, 0])
            #expect(wav.dropFirst(44).contains { $0 != 0 })
        }
        #expect(throws: TranscriptionError.audio) { try VoiceWAV.encode(mono: [], sampleRate: 0) }
        #expect(throws: TranscriptionError.audio) {
            try VoiceWAV.encode(mono: Array(repeating: 0, count: 16_000 * 120 + 1), sampleRate: 16_000)
        }
    }

    @Test func compatibleMultipart() async throws {
        let base = try #require(URL(string: "https://api.groq.com/openai/v1"))
        let profile = try VoiceServiceProfile.existing(baseURL: base, model: VoiceProvider.inferred(from: base).defaultModel)
        #expect(profile.url.absoluteString == VoiceProvider.groq.endpoint)
        let client = try VoiceTranscriptionClient(provider: .groq, profile: profile, key: "fixture") { request in
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            let type = try #require(request.value(forHTTPHeaderField: "Content-Type"))
            #expect(type.hasPrefix("multipart/form-data; boundary="))
            let body = try #require(request.httpBody)
            #expect(body.range(of: VoiceWAV.silence) != nil)
            let text = String(decoding: body, as: UTF8.self)
            #expect(text.contains("name=\"model\"\r\n\r\nwhisper-large-v3-turbo"))
            #expect(text.contains("name=\"file\"; filename=\"voice.wav\""))
            #expect(text.hasSuffix("--" + type.components(separatedBy: "=").last! + "--\r\n"))
            return (Data(#"{"text":" Hello "}"#.utf8), HTTPURLResponse(url: profile.url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(try await client.transcribe(VoiceWAV.silence) == "Hello")
    }

    @Test func flashRecognition() async throws {
        let profile = try VoiceServiceProfile(endpoint: VoiceProvider.volcengine.endpoint, model: "bigmodel",
                                              appID: "app", resourceID: VoiceServiceProfile.flashResource)
        let client = try VoiceTranscriptionClient(provider: .volcengine, profile: profile, key: "fixture") { request in
            #expect(request.value(forHTTPHeaderField: "X-Api-App-Key") == "app")
            #expect(request.value(forHTTPHeaderField: "X-Api-Access-Key") == "fixture")
            #expect(request.value(forHTTPHeaderField: "X-Api-Resource-Id") == "volc.bigasr.auc_turbo")
            #expect(request.value(forHTTPHeaderField: "X-Api-Sequence") == "-1")
            #expect(UUID(uuidString: request.value(forHTTPHeaderField: "X-Api-Request-Id") ?? "") != nil)
            let json = try JSONDecoder().decode([String: [String: String]].self, from: request.httpBody!)
            #expect(json["audio"]?["data"] == VoiceWAV.silence.base64EncodedString())
            #expect(json["request"]?["model_name"] == "bigmodel")
            return (Data(#"{"result":{"text":"测试"}}"#.utf8), HTTPURLResponse(url: profile.url, statusCode: 200, httpVersion: nil,
                    headerFields: ["X-Api-Status-Code": "20000000"])!)
        }
        #expect(try await client.transcribe(VoiceWAV.silence) == "测试")
        let silent = try VoiceTranscriptionClient(provider: .volcengine, profile: profile, key: "fixture") { _ in
            (Data(), HTTPURLResponse(url: profile.url, statusCode: 200, httpVersion: nil, headerFields: ["X-Api-Status-Code": "20000003"])!)
        }
        try await silent.checkConnection()
        await #expect(throws: TranscriptionError.noSpeech) { try await silent.transcribe(VoiceWAV.silence) }
    }

    @Test func flashServiceErrorsAndSingleKey() async throws {
        let profile = try VoiceServiceProfile(endpoint: VoiceProvider.volcengine.endpoint, model: "bigmodel",
                                              resourceID: VoiceServiceProfile.flashResource)
        for (code, error) in [("45000001", TranscriptionError.configuration), ("45000002", .audio),
                              ("45000151", .audio), ("55000031", .rateLimit), ("55000000", .network),
                              ("unrecognized", .invalidResponse)] {
            let client = try VoiceTranscriptionClient(provider: .volcengine, profile: profile, key: "fixture") { request in
                #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "fixture")
                #expect(request.value(forHTTPHeaderField: "X-Api-Access-Key") == nil)
                return (Data(), HTTPURLResponse(url: profile.url, statusCode: 200, httpVersion: nil,
                                                headerFields: ["X-Api-Status-Code": code])!)
            }
            await #expect(throws: error) { try await client.checkConnection() }
        }
    }

    @Test func failuresDoNotExposeSecrets() async throws {
        for url in ["https://u:key@example.org", "https://example.org?token=test", "https://example.org#key", "http://example.org"] {
            #expect(throws: TranscriptionError.configuration) { try VoiceServiceProfile(endpoint: url, model: "test") }
        }
        let profile = try VoiceServiceProfile(endpoint: VoiceProvider.openAI.endpoint, model: "whisper-1")
        #expect(throws: TranscriptionError.credential) { try VoiceTranscriptionClient(provider: .openAI, profile: profile, key: "") }
        for (code, failure) in [(401, TranscriptionError.credential), (403, .access), (429, .rateLimit),
                                (500, .network), (302, .invalidResponse), (200, .invalidResponse)] {
            let client = try VoiceTranscriptionClient(provider: .openAI, profile: profile, key: "test") { _ in
                (Data("private message".utf8), HTTPURLResponse(url: profile.url, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
            await #expect(throws: failure) { try await client.checkConnection() }
        }
    }
}

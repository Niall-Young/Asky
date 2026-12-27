import Foundation
import LocalStore
import ToolService

/// Separate service and destination-bound accounts prevent a synced endpoint edit reusing a token.
struct VoiceCredentials: Sendable {
    private static func account(_ provider: VoiceProvider, _ profile: VoiceServiceProfile) -> String {
        [provider.rawValue, profile.url.absoluteString, profile.appID].joined(separator: "\n")
    }

    static func contains(_ provider: VoiceProvider, profile: VoiceServiceProfile, root: URL) async -> Bool {
        let store = Keychain(service: "app.kulahere.voice", root: root)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: store.contains(account: account(provider, profile)))
            }
        }
    }

    private let read: @Sendable (String) throws -> String?
    private let write: @Sendable (String, String) throws -> Void

    init(root: URL) {
        let keychain = Keychain(service: "app.kulahere.voice", root: root)
        read = { try keychain.read(account: $0, allowInteraction: false) }
        write = { try keychain.set($0, account: $1) }
    }

    init(read: @escaping @Sendable (String) throws -> String?,
         write: @escaping @Sendable (String, String) throws -> Void) {
        self.read = read
        self.write = write
    }

    func key(for provider: VoiceProvider, profile: VoiceServiceProfile, saving newKey: String = "") async throws -> String {
        let account = Self.account(provider, profile)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let value = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { throw TranscriptionError.credential }
                        try write(value, account)
                        continuation.resume(returning: value)
                    } else {
                        guard let key = try read(account), !key.isEmpty else { throw TranscriptionError.credential }
                        continuation.resume(returning: key)
                    }
                } catch { continuation.resume(throwing: TranscriptionError.credential) }
            }
        }
    }
}

extension AppModel {
    var voiceProfiles: [ModelProfile] { modelProfileCatalog.profiles.filter { $0.configuration.localProvider == nil } }

    func configureVoiceRecognition() {
        voiceInputController.prepareTranscription = { [weak self] in
            guard let self else { throw CancellationError() }
            let settings = preferences.voiceModel
            guard settings.source != .system else { return nil }
            let client = try await transcriptionClient(settings)
            return { wav in try await client.transcribe(wav) }
        }
    }

    func transcriptionClient(_ settings: VoiceModelSettings, draftKey: String = "") async throws -> VoiceTranscriptionClient {
        switch settings.source {
        case .system: throw TranscriptionError.configuration
        case .existing:
            guard let profile = voiceProfiles.first(where: { $0.id == settings.profileID }),
                  let provider = profile.voiceProvider else {
                throw TranscriptionError.configuration
            }
            let config = profile.configuration
            let target = try VoiceServiceProfile.existing(baseURL: config.baseURL, model: settings.existingModel)
            guard let key = try? await readModelCredential(account: config.credentialRef) else {
                throw TranscriptionError.credential
            }
            return try VoiceTranscriptionClient(provider: provider, profile: target, key: key)
        case .dedicated:
            guard let profile = settings.connection else { throw TranscriptionError.configuration }
            let key = draftKey.isEmpty ? try await VoiceCredentials(root: store.root).key(for: settings.provider, profile: profile) : draftKey
            return try VoiceTranscriptionClient(provider: settings.provider, profile: profile, key: key)
        }
    }
}

import Foundation
import ToolService

enum VoiceInputOrigin {
    case globalDirect, inWindowHotkey, composer
}

enum VoiceGesturePhase: Equatable {
    case pressed(TimeInterval), handsFree

    mutating func release(at now: TimeInterval) -> Bool {
        guard case .pressed(let start) = self else { return false }
        if now - start >= 0.35 { return true }
        self = .handsFree
        return false
    }
}

struct VoiceEndpoint {
    var started: TimeInterval
    var lastSpeech: TimeInterval = 0
    var lastRevision: TimeInterval = 0

    enum Decision { case wait, finish, cancel }

    mutating func evaluate(at now: TimeInterval, level: Float, hasText: Bool,
                           globalHandsFree: Bool) -> Decision {
        if level >= 0.12 { lastSpeech = now }
        if !hasText && now - started >= 8 { return .cancel }
        if globalHandsFree && hasText && now - max(lastSpeech, lastRevision) >= 1.45 { return .finish }
        return .wait
    }
}

enum VoiceInputFailure: Error, Equatable {
    case microphone, speech, device, unavailable

    var message: String {
        switch self {
        case .microphone: L10n.text("请在系统设置中开启麦克风权限")
        case .speech: L10n.text("请在系统设置中开启语音识别权限")
        case .device: L10n.text("未检测到可用麦克风")
        case .unavailable: L10n.text("当前语言暂不支持语音识别")
        }
    }
}

@MainActor
enum VoiceAuthorization {
    static let required: [SystemPermission] = [.microphone, .speechRecognition]

    static func ensure(
        state: (SystemPermission) async -> PermissionState = { await SystemPermissions.state($0) },
        request: (SystemPermission) async throws -> PermissionState = { try await SystemPermissions.request($0) },
        beforePrompt: @MainActor () -> Void
    ) async throws {
        for permission in required {
            try Task.checkCancellation()
            var status = await state(permission)
            if status == .notDetermined {
                try Task.checkCancellation()
                beforePrompt()
                status = (try? await request(permission)) ?? .restricted
            }
            guard status == .authorized else {
                throw permission == .microphone ? VoiceInputFailure.microphone : VoiceInputFailure.speech
            }
        }
    }
}

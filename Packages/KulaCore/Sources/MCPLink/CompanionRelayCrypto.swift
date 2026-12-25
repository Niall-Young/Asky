import CryptoKit
import Foundation
import Security

/// Errors thrown by the zero-trust E2EE companion relay protocol core.
public enum CompanionRelayCryptoError: Error, Sendable, Equatable {
    case randomGenerationFailed
    case invalidPairingCode
    case invalidPublicKey
    case invalidNonce
    case invalidConfirmation
    case frameTooShort
    case frameOutOfOrder(expected: UInt64, actual: UInt64)
    case counterExhausted
    case encryptionFailed
}

/// URL-safe Base64 encoding/decoding without padding (accepts padded or standard Base64 on decode).
public enum CompanionBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var normalized = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: normalized)
    }
}

/// 1024-bit DTLS/IPsec-style sliding anti-replay window for one AEAD receive direction.
/// Accepts out-of-order frames within the latest 1024 counters while rejecting duplicates
/// and counters older than `next - 1024`.
public struct CompanionReplayWindow: Sendable, Equatable {
    public static let size: UInt64 = 1024
    private static let wordCount = Int(size / 64)

    /// One past the highest accepted frame counter.
    public private(set) var next: UInt64 = 0
    private var seen = [UInt64](repeating: 0, count: wordCount)

    public init() {}

    /// True if `counter` has not been seen yet and falls within or ahead of the active 1024-frame window.
    public func isFresh(_ counter: UInt64) -> Bool {
        if counter >= next { return true }
        if next - counter > Self.size { return false }
        let slot = Int(counter % Self.size)
        return (seen[slot / 64] & (1 << UInt64(slot % 64))) == 0
    }

    /// Marks an authenticated `counter` as accepted, advancing the sliding window if needed.
    public mutating func accept(_ counter: UInt64) {
        if counter >= next {
            if counter - next >= Self.size {
                for idx in seen.indices { seen[idx] = 0 }
            } else {
                var skipped = next
                while skipped < counter {
                    let slot = Int(skipped % Self.size)
                    seen[slot / 64] &= ~(1 << UInt64(slot % 64))
                    skipped &+= 1
                }
            }
            next = counter &+ 1
        }
        let slot = Int(counter % Self.size)
        seen[slot / 64] |= (1 << UInt64(slot % 64))
    }
}

/// Unidirectional `AES-256-GCM` authenticated stream using deterministic 96-bit counter nonces
/// (`4 zero bytes || big-endian UInt64 counter`) and a 1024-bit sliding `CompanionReplayWindow`.
public struct CompanionAEADStream: Sendable {
    private let key: SymmetricKey
    public private(set) var outboundCounter: UInt64 = 0
    public private(set) var replayWindow = CompanionReplayWindow()

    public init(key: SymmetricKey) {
        self.key = key
    }

    /// Seals `plaintext` into `nonce(12) || ciphertext || tag(16)`.
    public mutating func seal(_ plaintext: Data, authenticating aad: Data = Data()) throws -> Data {
        guard outboundCounter < UInt64.max else {
            throw CompanionRelayCryptoError.counterExhausted
        }
        var nonceBytes = Data(repeating: 0, count: 4)
        var bigEndian = outboundCounter.bigEndian
        withUnsafeBytes(of: &bigEndian) { nonceBytes.append(contentsOf: $0) }
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        guard let combined = box.combined else {
            throw CompanionRelayCryptoError.encryptionFailed
        }
        outboundCounter &+= 1
        return combined
    }

    /// Extracts the 64-bit counter embedded in bytes `4..<12` of a sealed frame's 12-byte nonce.
    public static func counter(of frame: Data) throws -> UInt64 {
        guard frame.count >= 12 + 16 else {
            throw CompanionRelayCryptoError.frameTooShort
        }
        let start = frame.startIndex
        for idx in 0..<4 where frame[start + idx] != 0 {
            throw CompanionRelayCryptoError.invalidNonce
        }
        return frame[(start + 4)..<(start + 12)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    /// Opens and authenticates one frame. Returns `nil` when `frame` is a replay or older than the 1024-frame window.
    /// Forged frames fail GCM authentication before `replayWindow` is mutated, preventing window-poisoning DoS.
    public mutating func open(_ frame: Data, authenticating aad: Data = Data()) throws -> Data? {
        let counter = try Self.counter(of: frame)
        guard replayWindow.isFresh(counter) else { return nil }
        let box = try AES.GCM.SealedBox(combined: frame)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: aad)
        replayWindow.accept(counter)
        return plaintext
    }

    /// Strict in-order variant (`0, 1, 2, ...`): returns `nil` on replay of an earlier frame,
    /// and throws `.frameOutOfOrder` if any intermediate frame was skipped.
    public mutating func openInOrder(_ frame: Data, authenticating aad: Data = Data()) throws -> Data? {
        let counter = try Self.counter(of: frame)
        if counter > replayWindow.next {
            throw CompanionRelayCryptoError.frameOutOfOrder(expected: replayWindow.next, actual: counter)
        }
        return try open(frame, authenticating: aad)
    }
}

/// Zero-plaintext E2EE companion channel core built strictly on Apple `CryptoKit`.
/// Never touches system proxy settings, DNS, or external runtimes.
public enum CompanionRelayCrypto {
    public static let protocolLabel = "asky-companion-e2e/v1"
    public static let pairingSecretByteCount = 32
    public static let handshakeNonceByteCount = 16

    public enum Role: Sendable, Equatable {
        /// Mobile companion initiating a session to the Mac host.
        case initiator
        /// Mac host responding to an authorized mobile companion.
        case responder
    }

    /// Ephemeral `P-256` ECDH key pair + 128-bit handshake nonce for one session establishment.
    public struct EphemeralHandshake: Sendable {
        public let privateKey: P256.KeyAgreement.PrivateKey
        public let nonce: Data

        /// 65-byte ANSI X9.63 uncompressed P-256 point (`0x04 || X || Y`).
        public var publicKeyX963: Data {
            privateKey.publicKey.x963Representation
        }

        public init(
            privateKey: P256.KeyAgreement.PrivateKey = .init(),
            nonce: Data? = nil
        ) throws {
            self.privateKey = privateKey
            if let nonce {
                guard nonce.count == CompanionRelayCrypto.handshakeNonceByteCount else {
                    throw CompanionRelayCryptoError.invalidNonce
                }
                self.nonce = nonce
            } else {
                self.nonce = try CompanionRelayCrypto.randomBytes(count: CompanionRelayCrypto.handshakeNonceByteCount)
            }
        }
    }

    public struct SessionKeys: Sendable {
        public let clientToServerKey: SymmetricKey
        public let serverToClientKey: SymmetricKey
        public let initiatorConfirmation: Data
        public let responderConfirmation: Data
        public let transcriptHash: Data
    }

    /// Bidirectional encrypted session pairing directional `AES-256-GCM` streams by role.
    public struct Session: Sendable {
        public let role: Role
        public let transcriptHash: Data
        public let localConfirmation: Data
        public let expectedPeerConfirmation: Data
        private var outbound: CompanionAEADStream
        private var inbound: CompanionAEADStream

        public init(role: Role, keys: SessionKeys) {
            self.role = role
            self.transcriptHash = keys.transcriptHash
            switch role {
            case .initiator:
                self.outbound = CompanionAEADStream(key: keys.clientToServerKey)
                self.inbound = CompanionAEADStream(key: keys.serverToClientKey)
                self.localConfirmation = keys.initiatorConfirmation
                self.expectedPeerConfirmation = keys.responderConfirmation
            case .responder:
                self.outbound = CompanionAEADStream(key: keys.serverToClientKey)
                self.inbound = CompanionAEADStream(key: keys.clientToServerKey)
                self.localConfirmation = keys.responderConfirmation
                self.expectedPeerConfirmation = keys.initiatorConfirmation
            }
        }

        public func verifyPeerConfirmation(_ tag: Data) throws {
            guard CompanionRelayCrypto.timingSafeEqual(tag, expectedPeerConfirmation) else {
                throw CompanionRelayCryptoError.invalidConfirmation
            }
        }

        public mutating func seal(_ plaintext: Data, authenticating aad: Data = Data()) throws -> Data {
            try outbound.seal(plaintext, authenticating: aad)
        }

        public mutating func open(_ frame: Data, authenticating aad: Data = Data()) throws -> Data? {
            try inbound.open(frame, authenticating: aad)
        }

        public mutating func openInOrder(_ frame: Data, authenticating aad: Data = Data()) throws -> Data? {
            try inbound.openInOrder(frame, authenticating: aad)
        }
    }

    // MARK: - Random & Pairing Secrets

    public static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: max(0, count))
        guard count == 0 || SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CompanionRelayCryptoError.randomGenerationFailed
        }
        return Data(bytes)
    }

    /// Generates a cryptographically strong 256-bit (32-byte) pairing secret.
    public static func generatePairingSecret() throws -> Data {
        try randomBytes(count: pairingSecretByteCount)
    }

    /// Generates an unpadded Base64URL 256-bit pairing code suitable for QR / Keychain storage.
    public static func generatePairingCode() throws -> String {
        CompanionBase64URL.encode(try generatePairingSecret())
    }

    /// Decodes and validates a 256-bit Base64URL pairing code.
    public static func decodePairingCode(_ code: String) throws -> Data {
        guard let secret = CompanionBase64URL.decode(code),
              secret.count == pairingSecretByteCount else {
            throw CompanionRelayCryptoError.invalidPairingCode
        }
        return secret
    }

    // MARK: - Blind Routing Token & Pairing Replaced Proof

    /// One-way `HKDF-SHA256` blind `routingToken` derived from the 256-bit pairing secret.
    /// Allows a stateless relay to route frames without ever learning the pairing secret.
    public static func routingToken(pairingSecret: Data) -> String {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingSecret),
            salt: Data("\(protocolLabel)/routing".utf8),
            info: Data("blind-routing-token".utf8),
            outputByteCount: 16
        )
        return CompanionBase64URL.encode(derived.withUnsafeBytes { Data($0) })
    }

    public static func routingToken(pairingCode: String) throws -> String {
        routingToken(pairingSecret: try decodePairingCode(pairingCode))
    }

    /// Authenticated `HMAC-SHA256` proof signed with the previous pairing secret over a fresh challenge nonce,
    /// proving that the Mac host genuinely rotated/replaced the pairing (preventing spoofed unpair DoS).
    public static func pairingReplacedProof(oldPairingSecret: Data, challengeNonce: Data) -> Data {
        var message = Data("\(protocolLabel)/pairing-replaced|".utf8)
        message.append(challengeNonce)
        let mac = HMAC<SHA256>.authenticationCode(
            for: message,
            using: SymmetricKey(data: oldPairingSecret)
        )
        return Data(mac)
    }

    public static func verifyPairingReplacedProof(
        _ proof: Data,
        oldPairingSecret: Data,
        challengeNonce: Data
    ) -> Bool {
        let expected = pairingReplacedProof(oldPairingSecret: oldPairingSecret, challengeNonce: challengeNonce)
        return timingSafeEqual(proof, expected)
    }

    // MARK: - Ephemeral P-256 ECDH + Transcript Hash Session Derivation

    public static func deriveSessionKeys(
        localHandshake: EphemeralHandshake,
        role: Role,
        peerPublicKeyX963: Data,
        peerNonce: Data,
        pairingSecret: Data
    ) throws -> SessionKeys {
        guard pairingSecret.count >= 16 else {
            throw CompanionRelayCryptoError.invalidPairingCode
        }
        guard peerNonce.count == handshakeNonceByteCount else {
            throw CompanionRelayCryptoError.invalidNonce
        }
        let peerPublicKey: P256.KeyAgreement.PublicKey
        do {
            peerPublicKey = try P256.KeyAgreement.PublicKey(x963Representation: peerPublicKeyX963)
        } catch {
            throw CompanionRelayCryptoError.invalidPublicKey
        }
        let sharedSecret = try localHandshake.privateKey.sharedSecretFromKeyAgreement(with: peerPublicKey)
        let ikm = sharedSecret.withUnsafeBytes { SymmetricKey(data: Data($0)) }

        let initiatorPub: Data
        let responderPub: Data
        let initiatorNonce: Data
        let responderNonce: Data
        switch role {
        case .initiator:
            initiatorPub = localHandshake.publicKeyX963
            responderPub = peerPublicKey.x963Representation
            initiatorNonce = localHandshake.nonce
            responderNonce = peerNonce
        case .responder:
            initiatorPub = peerPublicKey.x963Representation
            responderPub = localHandshake.publicKeyX963
            initiatorNonce = peerNonce
            responderNonce = localHandshake.nonce
        }

        var transcriptInput = Data(protocolLabel.utf8)
        transcriptInput.append(initiatorPub)
        transcriptInput.append(responderPub)
        transcriptInput.append(initiatorNonce)
        transcriptInput.append(responderNonce)
        let transcriptHash = Data(SHA256.hash(data: transcriptInput))

        func expand(_ label: String) -> Data {
            let derived = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: ikm,
                salt: pairingSecret,
                info: Data(label.utf8) + transcriptHash,
                outputByteCount: 32
            )
            return derived.withUnsafeBytes { Data($0) }
        }

        return SessionKeys(
            clientToServerKey: SymmetricKey(data: expand("c2s|")),
            serverToClientKey: SymmetricKey(data: expand("s2c|")),
            initiatorConfirmation: expand("confirm-i|"),
            responderConfirmation: expand("confirm-r|"),
            transcriptHash: transcriptHash
        )
    }

    public static func establishSession(
        localHandshake: EphemeralHandshake,
        role: Role,
        peerPublicKeyX963: Data,
        peerNonce: Data,
        pairingSecret: Data
    ) throws -> Session {
        let keys = try deriveSessionKeys(
            localHandshake: localHandshake,
            role: role,
            peerPublicKeyX963: peerPublicKeyX963,
            peerNonce: peerNonce,
            pairingSecret: pairingSecret
        )
        return Session(role: role, keys: keys)
    }

    public static func timingSafeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }
}

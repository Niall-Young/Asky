import CryptoKit
import Darwin
import Foundation
import Testing
import Contracts
import LocalStore
import ToolService
@testable import MCPLink
@testable import MCPGateway

@Suite("MCPSocketIsolation & CompanionRelayCrypto")
struct MCPSocketIsolationTests {
    private func makeGateway() throws -> (LocalStore, MCPGateway, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "mcp-iso-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try LocalStore(inMemoryWithRoot: root)
        let service = ToolService(store: store, policy: { .init(enabledSources: []) }, presenter: { _ in .rejected })
        return (store, MCPGateway(store: store, tools: service), root)
    }

    // MARK: - 1. Debug / Release Socket Path Isolation

    @Test func defaultSocketPathIsolatesDebugAndReleaseAndHonorsEnvOverride() {
        let releasePath = MCPLink.defaultSocketPath(bundleIdentifier: "app.kulahere.KulaHere", environment: [:])
        let debugPath = MCPLink.defaultSocketPath(bundleIdentifier: "app.kulahere.KulaHere.Debug", environment: [:])
        let overridePath = MCPLink.defaultSocketPath(
            bundleIdentifier: "app.kulahere.KulaHere.Debug",
            environment: ["ASKY_MCP_SOCKET": "/tmp/custom-asky.sock"]
        )
        let legacyOverridePath = MCPLink.defaultSocketPath(
            bundleIdentifier: "app.kulahere.KulaHere",
            environment: ["KULAHERE_MCP_SOCKET": "/tmp/legacy-asky.sock"]
        )

        #expect(releasePath.hasSuffix("/KulaHere/mcp.sock"))
        #expect(debugPath.hasSuffix("/KulaHere/mcp-debug.sock"))
        #expect(releasePath != debugPath)
        #expect(overridePath == "/tmp/custom-asky.sock")
        #expect(legacyOverridePath == "/tmp/legacy-asky.sock")
    }

    // MARK: - 2. Active Listener Guard & Inode-Checked Unlink

    @Test func secondServerRefusesToHijackLiveListenerSocket() throws {
        let (_, gw1, root1) = try makeGateway()
        let (_, gw2, root2) = try makeGateway()
        defer {
            try? FileManager.default.removeItem(at: root1)
            try? FileManager.default.removeItem(at: root2)
        }
        let socketPath = "/tmp/asky-iso-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(socketPath) }

        let server1 = MCPLinkServer(socketPath: socketPath, gateway: gw1)
        let server2 = MCPLinkServer(socketPath: socketPath, gateway: gw2)

        try server1.start()
        defer { server1.stop() }
        #expect(MCPLinkServer.hasActiveListener(at: socketPath))

        #expect(throws: POSIXError.self) {
            try server2.start()
        }
        // Server 1's socket must remain intact and alive.
        #expect(MCPLinkServer.hasActiveListener(at: socketPath))
    }

    @Test func staleSocketIsReplacedAndStopOnlyUnlinksMatchingInode() throws {
        let (_, gw, root) = try makeGateway()
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = "/tmp/asky-ino-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(socketPath) }

        // Create a stale bound socket (no active listener after close).
        let staleFD = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(staleFD >= 0)
        try #require(withUnixAddress(socketPath) { bind(staleFD, $0, $1) } == 0)
        close(staleFD)
        #expect(!MCPLinkServer.hasActiveListener(at: socketPath))

        let server = MCPLinkServer(socketPath: socketPath, gateway: gw)
        try server.start()
        #expect(MCPLinkServer.hasActiveListener(at: socketPath))

        // Simulate another process replacing the path with a different inode.
        unlink(socketPath)
        FileManager.default.createFile(atPath: socketPath, contents: Data("sentinel".utf8))
        var replacementStat = stat()
        try #require(lstat(socketPath, &replacementStat) == 0)

        // stop() must see inode mismatch and leave the replacement file untouched.
        server.stop()
        var afterStopStat = stat()
        #expect(lstat(socketPath, &afterStopStat) == 0)
        #expect(afterStopStat.st_ino == replacementStat.st_ino)
    }

    // MARK: - 3. CompanionRelayCrypto Zero-Trust E2EE & Anti-Replay

    @Test func pairingSecretRoutingTokenAndPairingReplacedProof() throws {
        let secretA = try CompanionRelayCrypto.generatePairingSecret()
        let secretB = try CompanionRelayCrypto.generatePairingSecret()
        #expect(secretA.count == 32)
        #expect(secretA != secretB)

        let codeA = CompanionBase64URL.encode(secretA)
        #expect(try CompanionRelayCrypto.decodePairingCode(codeA) == secretA)
        #expect(throws: CompanionRelayCryptoError.invalidPairingCode) {
            _ = try CompanionRelayCrypto.decodePairingCode("too-short")
        }

        let tokenA1 = CompanionRelayCrypto.routingToken(pairingSecret: secretA)
        let tokenA2 = try CompanionRelayCrypto.routingToken(pairingCode: codeA)
        let tokenB = CompanionRelayCrypto.routingToken(pairingSecret: secretB)
        #expect(tokenA1 == tokenA2)
        #expect(tokenA1 != tokenB)
        #expect(tokenA1 != codeA)

        let challenge = try CompanionRelayCrypto.randomBytes(count: 16)
        let proof = CompanionRelayCrypto.pairingReplacedProof(oldPairingSecret: secretA, challengeNonce: challenge)
        #expect(proof.count == 32)
        #expect(CompanionRelayCrypto.verifyPairingReplacedProof(proof, oldPairingSecret: secretA, challengeNonce: challenge))
        #expect(!CompanionRelayCrypto.verifyPairingReplacedProof(proof, oldPairingSecret: secretB, challengeNonce: challenge))
        #expect(!CompanionRelayCrypto.verifyPairingReplacedProof(proof, oldPairingSecret: secretA, challengeNonce: Data(repeating: 0xAA, count: 16)))
    }

    @Test func ephemeralECDHBidirectionalSessionEncryptionAndAuth() throws {
        let pairingSecret = try CompanionRelayCrypto.generatePairingSecret()
        let initiatorHS = try CompanionRelayCrypto.EphemeralHandshake()
        let responderHS = try CompanionRelayCrypto.EphemeralHandshake()

        var phone = try CompanionRelayCrypto.establishSession(
            localHandshake: initiatorHS,
            role: .initiator,
            peerPublicKeyX963: responderHS.publicKeyX963,
            peerNonce: responderHS.nonce,
            pairingSecret: pairingSecret
        )
        var mac = try CompanionRelayCrypto.establishSession(
            localHandshake: responderHS,
            role: .responder,
            peerPublicKeyX963: initiatorHS.publicKeyX963,
            peerNonce: initiatorHS.nonce,
            pairingSecret: pairingSecret
        )

        #expect(phone.transcriptHash == mac.transcriptHash)
        try phone.verifyPeerConfirmation(mac.localConfirmation)
        try mac.verifyPeerConfirmation(phone.localConfirmation)

        // Wrong pairing secret must fail mutual confirmation.
        let wrongSecret = try CompanionRelayCrypto.generatePairingSecret()
        let impostor = try CompanionRelayCrypto.establishSession(
            localHandshake: responderHS,
            role: .responder,
            peerPublicKeyX963: initiatorHS.publicKeyX963,
            peerNonce: initiatorHS.nonce,
            pairingSecret: wrongSecret
        )
        #expect(throws: CompanionRelayCryptoError.invalidConfirmation) {
            try phone.verifyPeerConfirmation(impostor.localConfirmation)
        }

        // Bidirectional AES-256-GCM encryption with AAD.
        let aad = Data("approval:req-1".utf8)
        let msgToMac = Data("approvedForSession".utf8)
        let frameToMac = try phone.seal(msgToMac, authenticating: aad)
        #expect(try mac.open(frameToMac, authenticating: aad) == msgToMac)

        // Wrong AAD or bit-flip tamper fails GCM authentication.
        let msgToPhone = Data("confirm:calendar_update_event".utf8)
        let frameToPhone = try mac.seal(msgToPhone, authenticating: aad)
        #expect(try phone.open(frameToPhone, authenticating: aad) == msgToPhone)

        // Replay of the exact same frame is dropped (returns nil).
        #expect(try phone.open(frameToPhone, authenticating: aad) == nil)

        // Tampered frame throws.
        let freshFrame = try mac.seal(Data("hello".utf8))
        var tampered = freshFrame
        tampered[tampered.count - 1] ^= 0xFF
        #expect(throws: (any Error).self) {
            _ = try phone.open(tampered)
        }
        // Legitimate frame still opens cleanly after tampered frame was rejected.
        #expect(try phone.open(freshFrame) == Data("hello".utf8))
    }

    @Test func replayWindowEnforces1024SlidingWindowAndBlocksForgedWindowPoisoning() throws {
        let key = SymmetricKey(size: .bits256)
        var sender = CompanionAEADStream(key: key)
        var receiver = CompanionAEADStream(key: key)

        // Generate 1060 frames (counters 0..<1060).
        var frames: [Data] = []
        for i in 0..<1060 {
            frames.append(try sender.seal(Data("msg-\(i)".utf8)))
        }

        // Out-of-order acceptance within the window: 5, 2, 4, 0.
        #expect(try receiver.open(frames[5]) == Data("msg-5".utf8))
        #expect(try receiver.open(frames[2]) == Data("msg-2".utf8))
        #expect(try receiver.open(frames[4]) == Data("msg-4".utf8))
        #expect(try receiver.open(frames[0]) == Data("msg-0".utf8))
        // Duplicates rejected as nil.
        #expect(try receiver.open(frames[2]) == nil)
        #expect(try receiver.open(frames[5]) == nil)

        // Forged high-counter frame must throw and NOT advance replayWindow.next.
        let nextBeforeForge = receiver.replayWindow.next
        var forged = frames[1059]
        forged[forged.count - 2] ^= 0x01
        #expect(throws: (any Error).self) {
            _ = try receiver.open(forged)
        }
        #expect(receiver.replayWindow.next == nextBeforeForge)

        // Advance window past 1024 by accepting counter 1050.
        #expect(try receiver.open(frames[1050]) == Data("msg-1050".utf8))
        // Counter 1 (< 1051 - 1024 = 27) is now outside the 1024-bit window and rejected.
        #expect(try receiver.open(frames[1]) == nil)
        // Counter 30 (inside [27, 1051) and unseen) is still accepted once, then rejected.
        #expect(try receiver.open(frames[30]) == Data("msg-30".utf8))
        #expect(try receiver.open(frames[30]) == nil)

        // Strict in-order stream rejects skipped counters.
        var strictSender = CompanionAEADStream(key: key)
        var strictReceiver = CompanionAEADStream(key: key)
        let f0 = try strictSender.seal(Data("0".utf8))
        let f1 = try strictSender.seal(Data("1".utf8))
        #expect(throws: CompanionRelayCryptoError.frameOutOfOrder(expected: 0, actual: 1)) {
            _ = try strictReceiver.openInOrder(f1)
        }
        #expect(try strictReceiver.openInOrder(f0) == Data("0".utf8))
        #expect(try strictReceiver.openInOrder(f1) == Data("1".utf8))
    }
}

import CommonCrypto
import CryptoKit
import Foundation
import zlib

/// Raycast exports use fixed cryptographic parameters. No credential lookup.
public struct RaycastArchive: Sendable {
    public enum Failure: Error, Equatable {
        case malformed, invalidHeader, unsupportedVersion(Int), headerCompression, payloadCompression
        case invalidJSON, tooLarge, shortPassword, authentication
    }

    public static let maximumSize = 128 * 1024 * 1024
    private static let headerLimit = 1_048_576
    private static let payloadLimit = 512 * 1024 * 1024
    private static let magic = Data("RAYCFG3\n".utf8)
    private enum Format: Sendable {
        case json, gzip, gcm(iv: Data, salt: Data), classic
    }
    private let format: Format
    private let body: Data

    public var requiresPassword: Bool {
        switch format {
        case .json, .gzip: false
        case .classic, .gcm: true
        }
    }

    public init(_ bytes: Data) throws {
        guard bytes.count <= Self.maximumSize else { throw Failure.tooLarge }
        guard bytes.starts(with: Self.magic) else {
            body = bytes
            if bytes.starts(with: [0x1f, 0x8b]) {
                format = .gzip
            } else if Self.looksLikeJSON(bytes) {
                format = .json
            } else if bytes.count > 32, bytes.count.isMultiple(of: kCCBlockSizeAES128),
                      !bytes.starts(with: "RAYCFG".utf8) {
                format = .classic
            } else {
                throw Failure.malformed
            }
            return
        }
        guard bytes.count >= 12 else { throw Failure.invalidHeader }
        let length = bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
        guard (1...Self.headerLimit).contains(length), length < bytes.count - 12 else { throw Failure.invalidHeader }
        let tail = bytes.dropFirst(12)
        let json: Data
        do { json = try Self.inflateGzip(tail.prefix(length), limit: Self.headerLimit) }
        catch Failure.payloadCompression { throw Failure.headerCompression }
        format = try Self.parseHeader(json)
        body = tail.dropFirst(length)
        if requiresPassword && body.count <= 16 { throw Failure.invalidHeader }
    }

    private static func looksLikeJSON(_ bytes: Data) -> Bool {
        let start = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        guard let first = bytes.dropFirst(start).first(where: { ![9, 10, 13, 32].contains($0) }),
              first == 0x7b || first == 0x5b else { return false }
        // Reject binary IVs that happen to start with a JSON delimiter.
        let prefix = bytes.prefix(64)
        return !prefix.contains { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 }
    }

    private static func parseHeader(_ json: Data) throws -> Format {
        guard let header = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let version = (header["schemaVersion"] ?? header["version"]) as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), let number = Int(version.stringValue)
        else { throw Failure.invalidHeader }
        guard (1...3).contains(number) else { throw Failure.unsupportedVersion(number) }
        let metadata: [String: Any]
        if let nested = header["encryption"] {
            guard let object = nested as? [String: Any] else { throw Failure.invalidHeader }
            metadata = object
        } else if header["iv"] != nil || header["salt"] != nil {
            metadata = header
        } else {
            return .gzip
        }
        guard let iv = metadata["iv"] as? String, let salt = metadata["salt"] as? String else {
            throw Failure.invalidHeader
        }
        return try .gcm(iv: decodeHex(iv), salt: decodeHex(salt))
    }

    public func unlock(password: String = "") throws -> Data {
        if requiresPassword && password.count < 8 { throw Failure.shortPassword }
        let compressed: Data
        switch format {
        case .json: return body
        case .gzip: compressed = body
        case let .gcm(iv, salt):
            compressed = try openGCM(password, iv: iv, salt: salt)
        case .classic:
            compressed = try openClassic(password)
        }
        do { return try Self.inflateGzip(compressed, limit: Self.payloadLimit) }
        catch Failure.payloadCompression {
            if case .classic = format { throw Failure.authentication }
            throw Failure.payloadCompression
        }
    }

    private func openGCM(_ password: String, iv: Data, salt: Data) throws -> Data {
        var key = try RaycastScrypt.derive(password, salt: salt)
        defer { key.resetBytes(in: 0..<key.count) }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                        ciphertext: body.dropLast(16), tag: body.suffix(16))
        guard let gzip = try? AES.GCM.open(box, using: SymmetricKey(data: key)) else {
            throw Failure.authentication
        }
        return gzip
    }

    private func openClassic(_ password: String) throws -> Data {
        let block = kCCBlockSizeAES128
        var key = Data(SHA256.hash(data: Data(password.utf8)))
        defer { key.resetBytes(in: 0..<key.count) }
        var result = Data(count: body.count - block)
        var written = 0
        let status = result.withUnsafeMutableBytes { output in
            body.withUnsafeBytes { input in
                key.withUnsafeBytes { secret in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            secret.baseAddress, secret.count, input.baseAddress, input.baseAddress?.advanced(by: block),
                            input.count - block, output.baseAddress, output.count, &written)
                }
            }
        }
        guard status == kCCSuccess, written >= 2, result.starts(with: [0x1f, 0x8b]) else { throw Failure.authentication }
        return result.prefix(written)
    }

    private static func decodeHex(_ value: String) throws -> Data {
        guard value.utf8.count == 32, value.allSatisfy(\.isHexDigit) else { throw Failure.invalidHeader }
        var output = Data()
        var digits = value[...]
        while !digits.isEmpty {
            guard let byte = UInt8(digits.prefix(2), radix: 16) else { throw Failure.invalidHeader }
            output.append(byte)
            digits = digits.dropFirst(2)
        }
        return output
    }

    static func inflateGzip(_ bytes: Data, limit: Int) throws -> Data {
        guard !bytes.isEmpty else { throw Failure.payloadCompression }
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.payloadCompression }
        defer { inflateEnd(&stream) }
        return try bytes.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var result = Data()
            var chunk = [UInt8](repeating: 0, count: 32_768)
            while true {
                let status = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let count = chunk.count - Int(stream.avail_out)
                guard count <= limit - result.count else { throw Failure.tooLarge }
                result.append(contentsOf: chunk.prefix(count))
                if status == Z_STREAM_END {
                    if stream.avail_in == 0 {
                        guard !result.isEmpty else { throw Failure.payloadCompression }
                        return result
                    }
                    guard stream.avail_in >= 2, stream.next_in[0] == 0x1f, stream.next_in[1] == 0x8b,
                          inflateReset(&stream) == Z_OK else { throw Failure.payloadCompression }
                    continue
                }
                guard status == Z_OK, count > 0 else { throw Failure.payloadCompression }
            }
        }
    }
}

/// RFC 7914 §§3–6. Parameters are internal constants, never sourced from an archive.
enum RaycastScrypt {
    private typealias Block = SIMD16<UInt32>

    static func derive(_ password: String, salt: Data, n: Int = 16384, r: Int = 8,
                       p: Int = 1, count: Int = 32) throws -> Data {
        let pass = Array(password.utf8CString)
        func expand(_ seed: Data, length: Int) throws -> Data {
            var output = Data(count: length)
            let status = output.withUnsafeMutableBytes { destination in
                seed.withUnsafeBytes { input in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass, pass.count - 1,
                                         input.bindMemory(to: UInt8.self).baseAddress, input.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 1,
                                         destination.bindMemory(to: UInt8.self).baseAddress, length)
                }
            }
            guard status == kCCSuccess else { throw RaycastArchive.Failure.malformed }
            return output
        }

        let width = 2 * r
        var bytes = try expand(salt, length: 64 * width * p)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        var history = [Block](repeating: .zero, count: n * width)
        defer { _ = history.withUnsafeMutableBytes { memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
        var state = [Block](repeating: .zero, count: width)
        var next = state
        for lane in 0..<p {
            let start = lane * width * 64
            // All supported macOS architectures are little endian.
            bytes.withUnsafeBytes { raw in
                for i in state.indices { state[i] = raw.loadUnaligned(fromByteOffset: start + 64 * i, as: Block.self) }
            }
            for round in 0..<(2 * n) {
                if round < n {
                    for i in state.indices { history[round * width + i] = state[i] }
                } else {
                    let index = Int(state[width - 1][0]) & (n - 1)
                    for i in state.indices { state[i] ^= history[index * width + i] }
                }
                var chain = state[width - 1]
                for i in state.indices {
                    chain = salsa(chain ^ state[i])
                    next[i / 2 + (i % 2) * r] = chain
                }
                swap(&state, &next)
            }
            state.withUnsafeBytes { bytes.replaceSubrange(start..<(start + $0.count), with: $0) }
        }
        return try expand(bytes, length: count)
    }

    private static func salsa(_ input: Block) -> Block {
        var x = input
        func rotate(_ word: UInt32, _ shift: Int) -> UInt32 {
            (word &<< shift) | (word &>> (32 - shift))
        }
        func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            x[b] ^= rotate(x[a] &+ x[d], 7)
            x[c] ^= rotate(x[b] &+ x[a], 9)
            x[d] ^= rotate(x[c] &+ x[b], 13)
            x[a] ^= rotate(x[d] &+ x[c], 18)
        }
        for _ in 0..<4 {
            quarter(0, 4, 8, 12)
            quarter(5, 9, 13, 1)
            quarter(10, 14, 2, 6)
            quarter(15, 3, 7, 11)
            quarter(0, 1, 2, 3)
            quarter(5, 6, 7, 4)
            quarter(10, 11, 8, 9)
            quarter(15, 12, 13, 14)
        }
        return x &+ input
    }
}

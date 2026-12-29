import CommonCrypto
import CryptoKit
import Foundation
import zlib

/// Raycast v2 export. Only the public wire format is used. No credential lookup.
public struct RaycastArchive: Sendable {
    public enum Failure: Error, Equatable { case malformed, tooLarge, shortPassword, authentication }
    public static let maximumSize = 128 * 1024 * 1024
    private static let magic = Data("RAYCFG3\n".utf8)
    private let iv: Data
    private let salt: Data
    private let sealed: Data

    private struct Header: Decodable {
        let schemaVersion: Int?
        let version: Int?
        let iv: String
        let salt: String
    }

    public init(_ bytes: Data) throws {
        guard bytes.count <= Self.maximumSize else { throw Failure.tooLarge }
        guard bytes.count > 28, bytes.starts(with: Self.magic) else { throw Failure.malformed }
        let length = bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
        guard (1...1_048_576).contains(length), length < bytes.count - 28 else { throw Failure.malformed }
        let tail = bytes.dropFirst(12)
        let json = try Self.inflateGzip(tail.prefix(length), limit: 1_048_576)
        guard let header = try? JSONDecoder().decode(Header.self, from: json),
              (header.schemaVersion ?? header.version) == 3 else { throw Failure.malformed }
        iv = try Self.decodeHex(header.iv)
        salt = try Self.decodeHex(header.salt)
        sealed = tail.dropFirst(length)
    }

    public func unlock(password: String) throws -> Data {
        guard password.count >= 8 else { throw Failure.shortPassword }
        var key = try RaycastScrypt.derive(password, salt: salt)
        defer { key.resetBytes(in: 0..<key.count) }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                        ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        guard let gzip = try? AES.GCM.open(box, using: SymmetricKey(data: key)) else {
            throw Failure.authentication
        }
        return try Self.inflateGzip(gzip, limit: 256 * 1024 * 1024)
    }

    private static func decodeHex(_ value: String) throws -> Data {
        guard value.utf8.count == 32, value.allSatisfy(\.isHexDigit) else { throw Failure.malformed }
        var output = Data()
        var digits = value[...]
        while !digits.isEmpty {
            guard let byte = UInt8(digits.prefix(2), radix: 16) else { throw Failure.malformed }
            output.append(byte)
            digits = digits.dropFirst(2)
        }
        return output
    }

    static func inflateGzip(_ bytes: Data, limit: Int) throws -> Data {
        guard !bytes.isEmpty else { throw Failure.malformed }
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.malformed }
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
                if status == Z_STREAM_END, stream.avail_in == 0, !result.isEmpty { return result }
                guard status == Z_OK, count > 0 else { throw Failure.malformed }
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

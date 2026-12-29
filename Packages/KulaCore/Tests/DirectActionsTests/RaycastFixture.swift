import CryptoKit
import Foundation
import zlib

/// Synthetic exports only. The test key was computed independently with OpenSSL's scrypt KDF.
enum RaycastFixture {
    static let password = "fixture-密码"
    static let json = #"""
    {
      "snippets":[{"title":"Signature","keyword":";sig","text":"Hello {clipboard} {uuid} {cursor}"},
                  {"name":"Today","text":"{date} {time} {datetime}"}],
      "quicklinks":{"quicklinks":[{"name":"Search","link":"https://example.org/?q={Query}","alias":"rql","openWith":"mac"}],
                    "openWithPlatforms":[{"id":"mac","bundleIdentifier":"com.apple.Safari"}]},
      "settings":{"commands":[
        {"id":"c:r:applications::-::launch::=::/System/Applications/Calculator.app","alias":"rcalc","hotkey":"⌃⌥⇧⌘K"},
        {"id":"c:r:window-management::-::leftHalf","alias":"rleft","hotkey":{"keyCode":123,"modifiers":["hyper"]}},
        {"id":"c:r:snippets::-::searchSnippets","alias":"rsn","hotkey":{"keyCode":1,"modifiers":["command","option","shift","control"]}},
        {"id":"c:r:third-party::-::leftHalf","alias":"ignore","hotkey":"⌘B"}]},
      "clipboardHistory":[{"pinned":true,"representations":[{"type":"text/plain","value":"Sample clip"}]}]
    }
    """#

    static func archive(payload: String = json, version: Int = 3) throws -> Data {
        let key = SymmetricKey(data: Data([
            0x2a,0xd9,0x86,0x11,0x4b,0x57,0x74,0x1e,0xbd,0x61,0x67,0xfc,0x70,0x44,0xfa,0x20,
            0x17,0xc0,0x43,0x34,0xee,0xfb,0xef,0xf3,0xde,0xcb,0xfe,0x71,0x03,0xd4,0x94,0xe9
        ]))
        let iv = Data((16..<32).map(UInt8.init))
        let header = gzip(#"{"schemaVersion":\#(version),"iv":"101112131415161718191a1b1c1d1e1f","salt":"000102030405060708090a0b0c0d0e0f"}"#)
        let box = try AES.GCM.seal(gzip(payload), using: key, nonce: AES.GCM.Nonce(data: iv))
        var result = Data("RAYCFG3\n".utf8)
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { result.append(contentsOf: $0) }
        return result + header + box.ciphertext + box.tag
    }

    static func gzip(_ text: String) -> Data {
        var stream = z_stream()
        precondition(deflateInit2_(&stream, 6, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY,
                                  ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        var buffer = Data(count: Int(deflateBound(&stream, uLong(text.utf8.count))))
        Data(text.utf8).withUnsafeBytes { input in
            buffer.withUnsafeMutableBytes { out in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(out.count)
                precondition(deflate(&stream, Z_FINISH) == Z_STREAM_END)
            }
        }
        return buffer.prefix(Int(stream.total_out))
    }
}

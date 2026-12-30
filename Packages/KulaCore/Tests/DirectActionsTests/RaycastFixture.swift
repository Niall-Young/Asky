import CommonCrypto
import CryptoKit
import Foundation
import zlib

/// Synthetic exports only. The test key was computed independently with OpenSSL's scrypt KDF.
enum RaycastFixture {
    static let password = "fixture-密码"
    static let fileName = "Raycast-X-2026-12-30 09.29.53.rayconfig"
    static let json = #"""
    {
      "snippets":{"snippets":[{"title":"Signature","keyword":";sig","text":"Hello {clipboard} {uuid} {cursor}"}], "packSnippets":[
                  {"name":"Today","text":"{date} {time} {datetime}","keyword":"not valid"}]},
      "quicklinks":{"quicklinks":[{"name":"Search","link":"https://example.org/?q={Query}","alias":"rql","openWith":"mac"}],
                    "packQuicklinks":[{"title":"Docs","url":"https://example.org/{argument name='topic'}","openWith":{"macOS":{"applicationPath":"/System/Applications/Calculator.app"}}}],
                    "openWithPlatforms":[{"id":"mac","macOS":{"bundleIdentifier":"com.apple.Safari"}}]},
      "settings":{
        "general":{"rootSearch":{"commands":[{"id":"c:r:applications::-::launch::=::/System/Applications/Calculator.app","alias":"rcalc","hotkey":"⌃⌥⇧⌘K"}]}},
        "internalExtensions":[{"id":"c:r:window-management","commands":[
          {"id":"c:r:window-management::-::leftHalf","alias":"rleft","hotkey":{"keyCode":123,"modifiers":["hyper"]}}]}],
        "commands":[{"id":"c:r:snippets::-::searchSnippets","alias":"rsn","hotkey":{"keyCode":1,"modifiers":["command","option","shift","control"]}}],
        "nodeExtensions":[{"id":"c:r:third-party","commands":[{"id":"leftHalf","alias":"ignore","hotkey":"⌘B"}]}]},
      "clipboardHistory":{"clipboardEntries":[
        {"createdAt":"2026-12-30T01:29:53.000Z","pinned":true,"items":[{"representations":[
          {"contentType":"blob","content":"missing.png"},{"contentType":"text","mimeType":"text/plain","content":"Sample clip"}]}]},
        {"createdAt":"2026-12-29T01:29:53Z","items":[{"representations":[{"contentType":"url","content":"https://example.org/"}]}]},
        {"items":[{"representations":[{"contentType":"blob","mimeType":"image/png","content":"missing.png"}]}]}
      ]}
    }
    """#

    static func largeJSON() -> String {
        let commands = Array(repeating: #"{"id":"leftHalf","alias":"rleft"}"#, count: 2_501)
        let snippets = (0..<2_002).map { #"{"name":"item\#($0)","text":"content"}"# }
        let clips = (0..<5_002).map {
            #"{"createdAt":\#(1700000000000 + 1000 * $0),"items":[{"representations":[{"contentType":"text","content":"clip\#($0)"}]}]}"#
        }
        return json.replacingOccurrences(of: #""commands":[{"id":"c:r:snippets"#,
                                        with: #""commands":["# + commands.joined(separator: ",") + #",{"id":"c:r:snippets"#)
            .replacingOccurrences(of: #""packSnippets":["#, with: #""packSnippets":["# + snippets.joined(separator: ",") + ",")
            .replacingOccurrences(of: #""clipboardEntries":["#, with: #""clipboardEntries":["# + clips.joined(separator: ",") + ",")
    }

    static func archive(payload: String = json, version: Int = 3, flat: Bool = false) throws -> Data {
        let key = SymmetricKey(data: Data([
            0x2a,0xd9,0x86,0x11,0x4b,0x57,0x74,0x1e,0xbd,0x61,0x67,0xfc,0x70,0x44,0xfa,0x20,
            0x17,0xc0,0x43,0x34,0xee,0xfb,0xef,0xf3,0xde,0xcb,0xfe,0x71,0x03,0xd4,0x94,0xe9
        ]))
        let iv = Data((16..<32).map(UInt8.init))
        let fields = #""iv":"101112131415161718191a1b1c1d1e1f","salt":"000102030405060708090a0b0c0d0e0f""#
        let encryption = flat ? fields : #""encryption":{\#(fields)}"#
        let header = gzip(#"{"exportedAt":"2026-12-30T01:29:53.000Z","appVersion":"1.94.0","osName":"macOS","osVersion":"26.0","osArch":"arm64","schemaVersion":\#(version),\#(encryption)}"#)
        let box = try AES.GCM.seal(gzip(payload), using: key, nonce: AES.GCM.Nonce(data: iv))
        return container(header, body: box.ciphertext + box.tag)
    }

    static func classic(_ payload: String = json) -> Data {
        let key = Data(SHA256.hash(data: Data(password.utf8)))
        let iv = Data(0..<16)
        let compressed = gzip(payload)
        var cipher = Data(count: compressed.count + kCCBlockSizeAES128)
        var written = 0
        let status = cipher.withUnsafeMutableBytes { output in
            compressed.withUnsafeBytes { source in
                key.withUnsafeBytes { key in
                    iv.withUnsafeBytes { iv in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                key.baseAddress, key.count, iv.baseAddress, source.baseAddress, source.count,
                                output.baseAddress, output.count, &written)
                    }
                }
            }
        }
        precondition(status == kCCSuccess)
        return iv + cipher.prefix(written)
    }

    static func container(_ header: Data, body: Data) -> Data {
        var result = Data("RAYCFG3\n".utf8)
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { result.append(contentsOf: $0) }
        return result + header + body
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

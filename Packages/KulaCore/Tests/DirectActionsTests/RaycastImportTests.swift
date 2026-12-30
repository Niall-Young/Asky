import Foundation
import Testing
@testable import DirectActions

@Suite struct RaycastImportTests {
    @Test func rfc7914Section12() throws {
        for (password, salt, n, r, p, expected) in [
            ("", "", 16, 1, 1, "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906"),
            ("password", "NaCl", 1024, 8, 16, "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b3731622eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640"),
            ("pleaseletmein", "SodiumChloride", 16384, 8, 1, "7023bdcb3afd7348461c06cd81fd38ebfda8fbba904f8e3ea9b543f6545da1f2d5432955613f0fcf62d49705242a9af9e61e85dc0d651e40dfcf017b45575887")
        ] {
            let bytes = try RaycastScrypt.derive(password, salt: Data(salt.utf8), n: n, r: r, p: p, count: 64)
            #expect(bytes.map { String(format: "%02x", $0) }.joined() == expected)
        }
    }

    @Test func authenticatedExport() throws {
        var bytes = try RaycastFixture.archive()
        let archive = try RaycastArchive(bytes)
        #expect(throws: RaycastArchive.Failure.shortPassword) { try archive.unlock(password: "abc") }
        #expect(throws: RaycastArchive.Failure.authentication) { try archive.unlock(password: "wrongpass") }
        let json = try archive.unlock(password: RaycastFixture.password)
        #expect(json == Data(RaycastFixture.json.utf8))
        let data = try RaycastPayload(json: json)
        #expect(archive.requiresPassword)
        #expect(data.snippets.count == 2)
        #expect(data.snippets.last?.keyword == "")
        #expect(data.links.last?.link.template == "https://example.org/{query}")
        #expect(data.links.last?.application == "/System/Applications/Calculator.app")
        #expect(data.clipCount == 3)
        #expect(data.clips.map(\.text) == ["Sample clip", "https://example.org/"])
        #expect(data.clips.last?.created != nil)
        #expect(data.links.first?.link.supportsQuery == true)
        #expect(data.links.first?.application == "com.apple.Safari")
        #expect(data.clips.first?.pinned == true)
        #expect(data.bindings.count == 4)
        bytes[bytes.count - 1] ^= 1
        #expect(throws: RaycastArchive.Failure.authentication) {
            try RaycastArchive(bytes).unlock(password: RaycastFixture.password)
        }
    }

    @Test func corruptOrEmpty() throws {
        let archive = try RaycastFixture.archive()
        for data in [Data(), Data("RAYCFG2\n".utf8) + archive.dropFirst(8)] {
            #expect(throws: RaycastArchive.Failure.malformed) { try RaycastArchive(data) }
        }
        for data in [archive.prefix(11), archive.prefix(29), archive.prefix(8) + Data(repeating: 255, count: 4) + archive.dropFirst(12)] {
            #expect(throws: RaycastArchive.Failure.invalidHeader) { try RaycastArchive(data) }
        }
        #expect(throws: RaycastArchive.Failure.unsupportedVersion(4)) { try RaycastArchive(RaycastFixture.archive(version: 4)) }
        for fields in [#""iv":"101112131415161718191a1b1c1d1e1f""#, #""encryption":null"#,
                       #""encryption":{"iv":"101112131415161718191a1b1c1d1e1f"},"salt":"000102030405060708090a0b0c0d0e0f""#,
                       #""encryption":{"iv":"101112131415161718191a1b1c1d1e1g","salt":"000102030405060708090a0b0c0d0e0f"}"#] {
            let header = RaycastFixture.gzip(#"{"version":2,\#(fields)}"#)
            let bad = RaycastFixture.container(header, body: RaycastFixture.gzip("{}"))
            #expect(throws: RaycastArchive.Failure.invalidHeader) { try RaycastArchive(bad) }
        }
        #expect(throws: RaycastArchive.Failure.headerCompression) {
            try RaycastArchive(RaycastFixture.container(Data([0]), body: Data([1])))
        }
        #expect(throws: RaycastArchive.Failure.invalidJSON) { try RaycastPayload(json: Data("{".utf8)) }
        #expect(throws: RaycastArchive.Failure.tooLarge) {
            try RaycastArchive.inflateGzip(RaycastFixture.gzip(String(repeating: "a", count: 50000)), limit: 49999)
        }
        #expect(throws: RaycastArchive.Failure.payloadCompression) {
            try RaycastArchive(RaycastFixture.archive(payload: "")).unlock(password: RaycastFixture.password)
        }
    }

    @Test func classicAndFlatHeaders() throws {
        let expected = Data(RaycastFixture.json.utf8)
        let flat = try RaycastArchive(RaycastFixture.archive(version: 2, flat: true))
        #expect(try flat.unlock(password: RaycastFixture.password) == expected)
        let classic = try RaycastArchive(RaycastFixture.classic())
        #expect(classic.requiresPassword)
        #expect(throws: RaycastArchive.Failure.authentication) { try classic.unlock(password: "incorrect") }
        #expect(try classic.unlock(password: RaycastFixture.password) == expected)
        for data in [RaycastFixture.gzip(RaycastFixture.json), expected] {
            let plain = try RaycastArchive(data)
            #expect(!plain.requiresPassword)
            #expect(try plain.unlock() == expected)
        }
    }

    @Test func multiMemberGzip() throws {
        let gzip = RaycastFixture.gzip
        let header = gzip(#"{"version":"#) + gzip("1}")
        let body = gzip("{") + gzip("") + gzip("}")
        let archive = try RaycastArchive(RaycastFixture.container(header, body: body))
        #expect(!archive.requiresPassword)
        #expect(try archive.unlock() == Data("{}".utf8))
        #expect(throws: RaycastArchive.Failure.tooLarge) { try RaycastArchive.inflateGzip(body, limit: 1) }
        for tail in [Data([1]), Data([31, 139]), gzip("x").dropLast()] {
            #expect(throws: RaycastArchive.Failure.payloadCompression) { try RaycastArchive(body + tail).unlock() }
        }
    }

    @Test func largeExport() throws {
        let archive = try RaycastArchive(RaycastFixture.archive(payload: RaycastFixture.largeJSON()))
        let data = try RaycastPayload(json: archive.unlock(password: RaycastFixture.password))
        #expect(data.snippetCount == 2_004)
        #expect(data.linkCount == 2)
        #expect(data.bindingCount == 2_505)
        #expect(data.clipCount == 5_005)
        #expect(data.clips.first?.created == Date(timeIntervalSince1970: 1700000000))
    }

    @Test func legacyPackagesAndRepresentations() throws {
        let json = #"""
        {"builtin_package_snippets":{"snippets":[{"name":"abc","text":"123","alias":"xyz"}]},
         "builtin_package_quicklinks":{"quicklinks":[{"name":"abc","url":"https://example.org","openWith":"browser"}]},
         "openWithPlatforms":{"browser":[{"platform":"windows","path":"browser.exe"},{"platform":"macOS","bundleId":"com.apple.Safari"}]},
         "clipboardHistory":[null,{"createdAt":1700000000,"items":[{"representations":[{"contentType":"url","data":"https://example.org"}]}]},
                             {"representations":[{"type":"text/plain","value":"Legacy"}]}],
         "settings":{"general":{"keyboard":{"custom":{"commands":[{"id":"leftHalf","alias":"left"}]}}}},
         "builtin_package_rootSearch":{"commands":[{"commandId":"a::=::~/Applications/Test.app","hotkey":"⌘T"}]}}
        """#
        let payload = try RaycastPayload(json: Data(json.utf8))
        #expect(payload.snippets.first?.keyword == "xyz")
        #expect(payload.links.first?.application == "com.apple.Safari")
        #expect(payload.clips.map(\.text) == ["https://example.org", "Legacy"])
        #expect(payload.clips.first?.created == Date(timeIntervalSince1970: 1700000000))
        #expect(payload.bindings.first?.alias == "left")
        #expect(payload.bindings.last?.key == "⌘T")
    }

    @Test func standaloneJSON() throws {
        let bytes = Data(#"[{"name":"Hello","text":"{date format=\"yyyy\"}","keyword":";hi"},{"name":"empty","text":""},null]"#.utf8)
        let data = try RaycastPayload(json: bytes, standalone: true)
        #expect(data.snippets.count == 1)
        #expect(data.snippets.first?.content == #"{date format="yyyy"}"#)
        #expect(data.snippets.first?.keyword == ";hi")
        let links = try RaycastPayload(json: Data(#"{"quicklinks":[{"name":"Example","link":"https://example.com/{argument name=\"q\"}/{argument}"},{"name":"bad","link":"javascript:alert()"}]}"#.utf8), standalone: true)
        #expect(links.links.map(\.link.template) == ["https://example.com/{query}/{query}"])
        #expect(try RaycastPayload(json: Data("[]".utf8)).snippets.isEmpty)
    }
}

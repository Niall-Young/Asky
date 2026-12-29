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
        #expect(data.snippets.count == 2)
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
        for data in [Data(), archive.prefix(11), archive.prefix(29), Data("RAYCFG2\n".utf8) + archive.dropFirst(8),
                     archive.prefix(8) + Data(repeating: 255, count: 4) + archive.dropFirst(12),
                     try RaycastFixture.archive(version: 4)] {
            #expect(throws: RaycastArchive.Failure.malformed) { try RaycastArchive(data) }
        }
        #expect(throws: RaycastArchive.Failure.tooLarge) {
            try RaycastArchive.inflateGzip(RaycastFixture.gzip(String(repeating: "a", count: 50000)), limit: 49999)
        }
        #expect(throws: RaycastArchive.Failure.malformed) {
            try RaycastArchive(RaycastFixture.archive(payload: "")).unlock(password: RaycastFixture.password)
        }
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

import Foundation
import Testing
@testable import DirectActions

@Suite("TerminalUTF8Carry & Environment Sanitization")
struct TerminalUTF8CarryTests {
    @Test func sanitizedEnvironmentAllowsSafeKeysAndStripsSecrets() {
        let dirty: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
            "HOME": "/Users/tester",
            "USER": "tester",
            "LOGNAME": "tester",
            "LANG": "zh_CN.UTF-8",
            "LC_ALL": "zh_CN.UTF-8",
            "LC_CTYPE": "UTF-8",
            "TMPDIR": "/tmp",
            "SSH_AUTH_SOCK": "/tmp/ssh.sock",
            "HTTP_PROXY": "http://127.0.0.1:7890",
            "HTTPS_PROXY": "http://127.0.0.1:7890",
            "ALL_PROXY": "socks5://127.0.0.1:7891",
            "NO_PROXY": "localhost,127.0.0.1",
            "http_proxy": "http://127.0.0.1:7890",
            "XDG_CONFIG_HOME": "/Users/tester/.config",
            "CUSTOM_SAFE_FLAG": "enabled",
            "UNLISTED_RANDOM_VAR": "should-drop",
            // High-risk secrets & hooks that must ALWAYS be stripped even if listed in allowedKeys
            "ASKY_MCP_CREDENTIAL": "kmcp_secret_123",
            "ASKY_INTERNAL_MODE": "1",
            "KULAHERE_MCP_CREDENTIAL": "legacy_secret",
            "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
            "OPENAI_API_KEY": "sk-openai-secret",
            "ANTHROPIC_API_KEY": "sk-ant-secret",
            "GITHUB_TOKEN": "ghp_secret",
            "AWS_SECRET": "aws-secret",
            "SIGNING_KEY": "private-key",
            "DB_PASSWORD": "hunter2",
        ]

        let clean = TerminalRunner.sanitizedEnvironment(
            from: dirty,
            allowedKeys: ["CUSTOM_SAFE_FLAG", "ASKY_MCP_CREDENTIAL", "OPENAI_API_KEY", "GITHUB_TOKEN", "DYLD_INSERT_LIBRARIES"]
        )

        #expect(clean["PATH"] == "/opt/homebrew/bin:/usr/bin:/bin")
        #expect(clean["HOME"] == "/Users/tester")
        #expect(clean["USER"] == "tester")
        #expect(clean["LOGNAME"] == "tester")
        #expect(clean["LANG"] == "zh_CN.UTF-8")
        #expect(clean["LC_ALL"] == "zh_CN.UTF-8")
        #expect(clean["LC_CTYPE"] == "UTF-8")
        #expect(clean["TMPDIR"] == "/tmp")
        #expect(clean["SSH_AUTH_SOCK"] == "/tmp/ssh.sock")
        #expect(clean["HTTP_PROXY"] == "http://127.0.0.1:7890")
        #expect(clean["HTTPS_PROXY"] == "http://127.0.0.1:7890")
        #expect(clean["ALL_PROXY"] == "socks5://127.0.0.1:7891")
        #expect(clean["NO_PROXY"] == "localhost,127.0.0.1")
        #expect(clean["http_proxy"] == "http://127.0.0.1:7890")
        #expect(clean["XDG_CONFIG_HOME"] == "/Users/tester/.config")
        #expect(clean["CUSTOM_SAFE_FLAG"] == "enabled")

        #expect(clean["UNLISTED_RANDOM_VAR"] == nil)
        #expect(clean["ASKY_MCP_CREDENTIAL"] == nil)
        #expect(clean["ASKY_INTERNAL_MODE"] == nil)
        #expect(clean["KULAHERE_MCP_CREDENTIAL"] == nil)
        #expect(clean["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(clean["OPENAI_API_KEY"] == nil)
        #expect(clean["ANTHROPIC_API_KEY"] == nil)
        #expect(clean["GITHUB_TOKEN"] == nil)
        #expect(clean["AWS_SECRET"] == nil)
        #expect(clean["SIGNING_KEY"] == nil)
        #expect(clean["DB_PASSWORD"] == nil)
    }

    @Test func completeUTF8PrefixLengthSplitsMultiByteBoundariesSafely() {
        let sample = "Aé中🚀B"
        let raw = Data(sample.utf8)

        // Feed one byte at a time to simulate worst-case arbitrary pipe fragmentation.
        var carry = Data()
        var decoded = ""
        for byte in raw {
            carry.append(byte)
            let cut = TerminalRunner.completeUTF8PrefixLength(carry)
            if cut > 0 {
                let chunk = Data(carry.prefix(cut))
                carry = Data(carry.dropFirst(cut))
                decoded += String(decoding: chunk, as: UTF8.self)
            }
        }
        #expect(carry.isEmpty)
        #expect(decoded == sample)
        #expect(!decoded.contains("\u{FFFD}"))

        // Explicit 2-, 3-, and 4-byte boundary checks.
        let twoByte = Data("é".utf8) // C3 A9
        #expect(TerminalRunner.completeUTF8PrefixLength(twoByte.prefix(1)) == 0)
        #expect(TerminalRunner.completeUTF8PrefixLength(twoByte) == 2)

        let threeByte = Data("中".utf8) // E4 B8 AD
        #expect(TerminalRunner.completeUTF8PrefixLength(threeByte.prefix(1)) == 0)
        #expect(TerminalRunner.completeUTF8PrefixLength(threeByte.prefix(2)) == 0)
        #expect(TerminalRunner.completeUTF8PrefixLength(threeByte) == 3)

        let fourByte = Data("🚀".utf8) // F0 9F 9A 80
        #expect(TerminalRunner.completeUTF8PrefixLength(fourByte.prefix(1)) == 0)
        #expect(TerminalRunner.completeUTF8PrefixLength(fourByte.prefix(2)) == 0)
        #expect(TerminalRunner.completeUTF8PrefixLength(fourByte.prefix(3)) == 0)
        #expect(TerminalRunner.completeUTF8PrefixLength(fourByte) == 4)
    }

    @Test func streamingChineseOutputAcross16KBChunksHasNoReplacementChar() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("utf8-carry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 16_384 is not divisible by 3 (16384 % 3 == 1), so repeating 3-byte Chinese characters
        // guarantees a multibyte UTF-8 split right on the 16KB Darwin.read boundary.
        let runner = TerminalRunner(memoryLimit: 256 * 1024, spillDirectory: dir)
        let cmd = "/usr/bin/python3 -c 'import sys; s = \"中文测试🚀\" * 3000; sys.stdout.write(s); sys.stdout.flush()'"
        var output = ""
        var exitCode: Int32?
        for await event in runner.run(cmd, workingDirectory: dir) {
            switch event {
            case .stdout(let text): output += text
            case .exited(let code, _): exitCode = code
            default: break
            }
        }
        let expected = String(repeating: "中文测试🚀", count: 3000)
        #expect(exitCode == 0)
        #expect(!output.contains("\u{FFFD}"))
        #expect(output == expected)
    }

    @Test func runnerUsesSanitizedEnvironmentByDefault() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("term-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runner = TerminalRunner(spillDirectory: dir)
        var output = ""
        for await event in runner.run("env", workingDirectory: dir) {
            if case .stdout(let text) = event { output += text }
        }
        let keys = output.split(separator: "\n").compactMap { line -> String? in
            line.split(separator: "=", maxSplits: 1).first.map(String.init)
        }
        for key in keys {
            #expect(!TerminalRunner.isForbiddenEnvironmentKey(key), "Leaked forbidden env key: \(key)")
        }
    }
}

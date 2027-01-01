import Contracts
import Foundation
import os
import Testing
@testable import ToolService

struct LocalAIFramingTests {
    @Test(arguments: [1, 16_384])
    func fragmentedOutput(chunk: Int) throws {
        let process = try LocalAIProcess(URL(filePath: "/bin/cat"), timeout: 30, cancelled: .init(initialState: false))
        let text = String(repeating: "x", count: 65_537)
        let bytes = Data("\"\(text)\"\n\ntrue\r\n\"跨块\"\nnull".utf8)
        var frames: [JSONValue] = []
        for start in stride(from: 0, to: bytes.count, by: chunk) {
            try process.appendOutput(bytes[start..<min(start + chunk, bytes.count)])
            while let frame = try process.nextFrame(atEOF: false) { frames.append(frame) }
        }
        #expect(frames == [.string(text), .bool(true), .string("跨块")])
        #expect(try process.next() == JSONValue.null)
        #expect(try process.next() == nil)
        #if DEBUG
        #expect(process.scannedBytes == bytes.count)
        #endif
    }

    @Test(arguments: [19, mcpMessageLimit])
    func responseBudget(limit: Int) throws {
        let process = try LocalAIProcess(URL(filePath: "/bin/cat"), timeout: 30, cancelled: .init(initialState: false))
        process.beginResponse(limit: limit)
        let text = String(repeating: "x", count: limit - 3)
        let bytes = Data("\"\(text)\"\n".utf8)
        for start in stride(from: 0, to: limit, by: 16_384) {
            let end = min(limit, start + 16_384)
            try process.appendOutput(bytes[start..<end])
            let frame = try process.nextFrame(atEOF: false)
            #expect(frame == (end == limit ? .string(text) : nil))
        }
        #if DEBUG
        #expect(process.scannedBytes == limit)
        #endif
        process.beginResponse(limit: limit)
        try process.appendOutput(Data(repeating: 32, count: limit))
        #expect(try process.nextFrame(atEOF: false) == nil)
        #expect(throws: LocalAIError.tooLarge) { try process.appendOutput(Data([10])) }
        process.cleanup()
        process.beginResponse(limit: limit)
        try process.appendOutput(Data("true".utf8))
        #expect(try process.next() == .bool(true))
    }

    @Test func cancelledPartialFrame() throws {
        let flag = OSAllocatedUnfairLock(initialState: false)
        let process = try LocalAIProcess(URL(filePath: "/bin/cat"), timeout: 10, cancelled: flag)
        try process.appendOutput(Data("false\ntru".utf8))
        #expect(try process.nextFrame(atEOF: false) == .bool(false))
        #expect(try process.nextFrame(atEOF: false) == nil)
        flag.withLock { $0 = true }
        #expect(throws: CancellationError.self) { try process.next() }
        process.cleanup()
        flag.withLock { $0 = false }
        try process.appendOutput(Data("true\n".utf8))
        #expect(try process.next() == .bool(true))
    }
}

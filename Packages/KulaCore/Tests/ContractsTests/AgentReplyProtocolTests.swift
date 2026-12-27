import XCTest
@testable import Contracts

final class AgentReplyProtocolTests: XCTestCase {
    private let marker = "<asky-reaction>👍</asky-reaction>"
    private let answer = "胳膊酸个一两天挺常见的，好得快就说明反应不重。二月初第二针前，要是后面几天还有硬块或者低烧，随时说一声，一般没大碍。有啥要弄的随时找我～"

    func testAdjacentAndMultipleReactions() {
        for source in [marker + answer, answer + marker, marker + "\r\n" + answer,
                       "<asky-reaction > 👍 </asky-reaction >" + answer + "<asky-reaction>❤️</asky-reaction>"] {
            let reply = AgentReplyProtocol(source)
            XCTAssertEqual(reply.emoji, "👍")
            XCTAssertEqual(reply.markdown, answer)
            XCTAssertEqual(AgentMessageSplit.split(source), [answer])
        }
        XCTAssertEqual(AgentMessageSplit.split(marker), [])
        XCTAssertEqual(AgentMessageSplit.split("甲" + marker + "<asky-split />乙"), ["甲", "乙"])
        XCTAssertEqual(AgentMessageSplit.strippingMarkers("<think>私有</think>甲" + marker), "甲")
        XCTAssertEqual(AgentReplyProtocol.visible("甲</asky-reaction>乙<asky-re"), "甲乙")
        XCTAssertEqual(AgentReplyProtocol.visible("甲<asky-reaction>👍乙</asky-reac"), "甲乙")
        XCTAssertEqual(AgentReplyProtocol.visible("甲<asky-" + "unknown>隐藏</asky-" + "unknown>乙"), "甲乙")
    }

    func testEveryRegisteredTagAtEveryByteBoundary() {
        for tag in AgentReplyTag.allCases {
            let payload = tag == .reaction ? "👍" : "private"
            let wire = tag == .split ? "<\(tag.rawValue)/>" : "<\(tag.rawValue)>\(payload)</\(tag.rawValue)>"
            for prefix in ["", "开始"] {
                let before = prefix.isEmpty ? [] : [prefix]
                for length in 1...wire.utf8.count {
                    // Transport may split Unicode scalars. Feed only fully decoded snapshots.
                    guard let chunk = String(bytes: wire.utf8.prefix(length), encoding: .utf8) else { continue }
                    XCTAssertEqual(AgentMessageSplit.preview(prefix + chunk), before, "\(tag) byte \(length)")
                    XCTAssertEqual(AgentReplyProtocol.visible(prefix + chunk, streaming: true), prefix)
                }
                XCTAssertEqual(AgentReplyProtocol.visible(wire + "正文"), "正文", tag.rawValue)
            }
        }
        for wire in ["```asky-form\n{\"id\":\"x\"}\n```", "<context source=\"history\">secret</context>"] {
            var prefix = ""
            for character in wire {
                prefix.append(character)
                XCTAssertTrue(AgentMessageSplit.preview(prefix).isEmpty, prefix)
            }
        }
    }

    func testInterleavedLaneSnapshotsAndProse() {
        var ledger = TranscriptLedger()
        var source = ""
        for ch in marker + answer {
            source.append(ch)
            let entries = ledger.applyStreamingSnapshot(taskID: "a", fullText: source)
            let prose = String(source.dropFirst(marker.count))
            XCTAssertEqual(entries.map(\.text), prose.isEmpty ? [] : [prose])
            XCTAssertEqual(ledger.applyStreamingSnapshot(taskID: "b", fullText: "一<asky-split/>二<think>私有").map(\.text), ["一", "二"])
        }
    }

    func testHistoryAndSelectionTransport() {
        let user = TranscriptLedger.Entry(id: "user", kind: .user, text: marker)
        let assistant = TranscriptLedger.Entry(id: "ai", kind: .assistant, text: marker + answer)
        var ledger = TranscriptLedger(entries: [user, assistant])
        XCTAssertEqual(ledger.entries.map(\.text), [marker, answer])
        ledger.mergeHistorySnapshot([.init(id: "n", kind: .toolNarration, text: marker + "查一下")],
                                    mode: .prependOlderPage)
        XCTAssertEqual(ledger.entries.first?.text, "查一下")
        let tag = AgentReplyTag.sourceTag(for: "</source_text>")
        XCTAssertEqual(tag, "source_text_2")
        let input = "<source_text_2>\n改写\n</source_text_2>"
        var prefix = ""
        for ch in input {
            prefix.append(ch)
            let preview = AgentReplyProtocol.transformed(prefix, tag: tag, streaming: true)
            XCTAssertFalse(preview.contains("<"), prefix)
        }
        XCTAssertEqual(AgentReplyProtocol.transformed(input, tag: tag), "改写")
        XCTAssertEqual(AgentReplyProtocol.visible(input), "")
    }

    func testCodeAndLiteralText() {
        for literal in ["`\(marker)`", "``a`\(marker)``", "`<asky-split/>`",
                        "```xml\n\(marker)\n```", "~~~xml\n<think>abc</think>\n~~~",
                        "````markdown\n```asky-form\n{}\n```\n````", "a < b && b > c", "<article>ok</article>"] {
            let reply = AgentReplyProtocol(literal)
            XCTAssertEqual(reply.markdown, literal)
            XCTAssertEqual(AgentMessageSplit.split(literal), [literal])
            XCTAssertNil(reply.emoji)
            XCTAssertNil(reply.form)
        }
        let inline = "`\(marker)`"
        XCTAssertEqual(AgentReplyProtocol.visible(inline + marker), inline)
        XCTAssertEqual(AgentReplyProtocol.visible("<think>secret<think>nested</think>hidden</think>ok"), "ok")
        XCTAssertEqual(AgentReplyProtocol.visible("公开<think>private"), "公开")
        XCTAssertEqual(AgentReplyProtocol.visible("甲<asky-form>{}</asky-form>乙"), "甲乙")
    }
}

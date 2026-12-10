import Foundation
import Testing
@testable import Contracts

struct GeneratedFileCardTests {
    @Test func codableRoundTripAndMetadata() throws {
        let card = GeneratedFileCard(
            id: "file-1",
            fileName: "Q3-Report.pdf",
            path: "/tmp/Q3-Report.pdf",
            byteSize: 24_576,
            summary: "第三季度产品复盘报告",
            pageCount: 3,
            managed: true
        )
        #expect(card.fileExtension == "pdf")
        #expect(card.formatBadge == "PDF")
        #expect(card.mimeType == "application/pdf")
        #expect(card.pageCount == 3)
        #expect(card.attachmentRef.kind == .file)
        #expect(card.attachmentRef.path == "/tmp/Q3-Report.pdf")

        let data = try JSONEncoder().encode(card)
        let decoded = try JSONDecoder().decode(GeneratedFileCard.self, from: data)
        #expect(decoded == card)
    }

    @Test func extractsCardsFromFileCreateResult() {
        let output: JSONValue = [
            "fileName": "summary.md",
            "path": "/tmp/Attachments/Generated/abc/summary.md",
            "fileExtension": "md",
            "mimeType": "text/markdown",
            "byteSize": 512,
            "summary": "会议纪要",
            "managed": true
        ]
        let completed = ExecutionResult(requestID: "req-1", status: .completed, output: output, readback: output)
        let cards = GeneratedFileCard.from(tool: "file_create", result: completed)
        #expect(cards.count == 1)
        #expect(cards[0].id == "req-1")
        #expect(cards[0].fileName == "summary.md")
        #expect(cards[0].formatBadge == "MD")
        #expect(cards[0].summary == "会议纪要")
        #expect(cards[0].managed == true)
        #expect(cards[0].attachmentRef.kind == .text)

        let failed = ExecutionResult(requestID: "req-2", status: .failed, output: output)
        #expect(GeneratedFileCard.from(tool: "file_create", result: failed).isEmpty)
    }

    @Test func extractsCardsFromPluginOutputs() {
        let singleResult = ExecutionResult(
            requestID: "p-1",
            status: .completed,
            output: [
                "generatedFile": [
                    "path": "/tmp/export.csv",
                    "byteSize": 1024
                ]
            ]
        )
        let singleCards = GeneratedFileCard.from(tool: "plugin_demo__export", result: singleResult)
        #expect(singleCards.count == 1)
        #expect(singleCards[0].fileName == "export.csv")
        #expect(singleCards[0].managed == false)

        let multiResult = ExecutionResult(
            requestID: "p-2",
            status: .completed,
            output: [
                "generatedFiles": [
                    ["path": "/tmp/a.pdf", "byteSize": 2048, "pageCount": 2],
                    ["path": "/tmp/b.json", "byteSize": 256]
                ]
            ]
        )
        let multiCards = GeneratedFileCard.from(tool: "plugin_demo__batch", result: multiResult)
        #expect(multiCards.count == 2)
        #expect(multiCards[0].pageCount == 2)
        #expect(multiCards[1].fileExtension == "json")
    }

    @Test func replyDisplayTextAndContextDetail() {
        let withSummary = GeneratedFileCard(
            id: "f-1",
            fileName: "复盘报告.pdf",
            path: "/tmp/Attachments/复盘报告.pdf",
            byteSize: 4096,
            summary: "第四季度产品复盘",
            pageCount: 5
        )
        #expect(withSummary.replyDisplayText == "复盘报告.pdf\n第四季度产品复盘")
        #expect(withSummary.replyContextDetail.contains("文件路径：/tmp/Attachments/复盘报告.pdf"))
        #expect(withSummary.replyContextDetail.contains("类型：application/pdf"))
        #expect(withSummary.replyContextDetail.contains("页数：5"))

        let withoutSummary = GeneratedFileCard(
            id: "f-2",
            fileName: "notes.md",
            path: "/tmp/notes.md",
            byteSize: 128
        )
        #expect(withoutSummary.replyDisplayText == "notes.md")
        #expect(withoutSummary.replyContextDetail.contains("文件路径：/tmp/notes.md"))
        #expect(withoutSummary.replyContextDetail.contains("类型：text/markdown"))
    }
}

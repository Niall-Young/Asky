import AppKit
import Contracts
import Foundation
import LocalStore
import PDFKit
import Testing
@testable import ToolService

struct FileCreateToolTests {
    @Test func rejectsUnsafeAndUnknownExtensions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let tool = FileCreateTool { directory }
        for ext in ["terminal", "COMMAND", "workflow", "webloc", "applescript", "sh", "js", "app",
                    "shortcut", "mobileconfig", "plist", "unknown", ""] {
            do {
                _ = try await tool.execute(["fileName": .string("Report." + ext), "content": "data"])
                Issue.record("Unsafe extension accepted")
            } catch let error as ToolError {
                #expect(error.code == .invalidArguments)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func documentLinksOnlyUseWebAndMailSchemes() {
        for raw in ["javascript:alert(1)", "JaVaScRiPt:run", "data:text/html,test", "file:///tmp/test", "//host/path",
                    "http://example.org", "HTTPS://example.org", "mailto:user@example.org"] {
            let allowed = ["http", "https", "mailto"].contains(URL(string: raw)?.scheme?.lowercased() ?? "")
            let links = [DocumentInline.link(label: "<label>", url: raw)]
            let html = HTMLDocumentRenderer.render(blocks: [.paragraph(links)], title: nil)
            #expect(html.contains("<a href=") == allowed)
            #expect(html.contains("&lt;label&gt;"))
            let rich = DocumentPDFRenderer.buildAttributedString(inlines: links, baseSize: 11, weight: .regular,
                                                                 color: .black, lineSpacing: 4)
            #expect(rich.string == "<label>")
            #expect((rich.attribute(.link, at: 0, effectiveRange: nil) != nil) == allowed)
            #expect((rich.attribute(.underlineStyle, at: 0, effectiveRange: nil) != nil) == allowed)
        }
    }

    private func makeTempStore() throws -> (LocalStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AskyFileCreate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try LocalStore(root: root)
        return (store, root)
    }

    @Test func generatesValidMultiPagePDFWithCJKAndTables() throws {
        var markdown = """
        # 第三季度产品复盘报告

        这是一份由 **Asky** 自动生成的 *PDF* 测试文档，包含 `inline code`、列表与表格。

        ## 核心指标

        | 指标 | Q2 | Q3 | 环比 |
        | --- | --- | --- | --- |
        | 活跃用户 | 12,400 | 18,900 | +52.4% |
        | 留存率 | 64% | 71% | +7% |

        > 关键结论：原生桌面体验显著提升了高频用户粘性。

        ```swift
        struct Metric {
            let name: String
            let value: Double
        }
        ```

        ---

        ## 行动项

        - [x] 完成 PDF 原生渲染引擎
        - [ ] 持续优化排版细节
        """
        // Add enough paragraphs to trigger multi-page pagination
        for index in 1...40 {
            markdown += "\n\n### 章节 \(index)\n\n第 \(index) 段详细记录了产品迭代过程中的关键里程碑、性能指标以及下一阶段的交付计划。"
        }

        let output = try DocumentFileGenerator.generate(content: markdown, fileExtension: "pdf", title: "Q3 复盘")
        #expect(output.data.starts(with: Data("%PDF-".utf8)))
        #expect((output.pageCount ?? 0) >= 2)

        let pdf = try #require(PDFDocument(data: output.data))
        #expect(pdf.pageCount == output.pageCount)
        let extracted = pdf.string ?? ""
        #expect(extracted.contains("第三季度产品复盘报告"))
        #expect(extracted.contains("活跃用户"))
        #expect(extracted.contains("章节 40"))
    }

    @Test func generatesValidDOCXAndRTFAndHTMLAndCSV() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AskyDocGen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sampleMarkdown = """
        # 周报

        本周完成 **文件卡片** 功能，包含以下内容：

        1. PDF 导出
        2. DOCX 导出
        """

        // DOCX
        let docxOut = try DocumentFileGenerator.generate(content: sampleMarkdown, fileExtension: "docx", title: "周报")
        #expect(docxOut.data.starts(with: Data([0x50, 0x4B]))) // ZIP / OOXML header
        let docxURL = root.appendingPathComponent("weekly.docx")
        try docxOut.data.write(to: docxURL)
        let docxAttr = try NSAttributedString(url: docxURL, options: [:], documentAttributes: nil)
        #expect(docxAttr.string.contains("周报"))
        #expect(docxAttr.string.contains("文件卡片"))
        guard case .richDocument? = PreviewFile(url: docxURL) else {
            Issue.record("Expected richDocument preview for .docx")
            return
        }

        // RTF
        let rtfOut = try DocumentFileGenerator.generate(content: sampleMarkdown, fileExtension: "rtf", title: "周报")
        #expect(rtfOut.data.starts(with: Data("{\\rtf".utf8)))
        let rtfURL = root.appendingPathComponent("weekly.rtf")
        try rtfOut.data.write(to: rtfURL)
        guard case .richDocument? = PreviewFile(url: rtfURL) else {
            Issue.record("Expected richDocument preview for .rtf")
            return
        }

        // HTML from Markdown vs raw HTML
        let htmlFromMD = try DocumentFileGenerator.generate(content: "# Hello\n\nWorld", fileExtension: "html", title: "Hello")
        let htmlString = String(decoding: htmlFromMD.data, as: UTF8.self)
        #expect(htmlString.contains("<!DOCTYPE html>"))
        #expect(htmlString.contains("<h1>Hello</h1>"))

        let rawHTML = "<!DOCTYPE html><html><body>Custom</body></html>"
        let htmlVerbatim = try DocumentFileGenerator.generate(content: rawHTML, fileExtension: "html")
        #expect(String(decoding: htmlVerbatim.data, as: UTF8.self) == rawHTML)

        // CSV with BOM + PreviewFile strips BOM
        let csvOut = try DocumentFileGenerator.generate(content: "姓名,分数\n张三,98", fileExtension: "csv")
        #expect(csvOut.data.starts(with: Data([0xEF, 0xBB, 0xBF])))
        let csvURL = root.appendingPathComponent("scores.csv")
        try csvOut.data.write(to: csvURL)
        guard case .plainText(let previewText, _)? = try await PreviewFile(url: csvURL)?.load() else {
            Issue.record("Expected plainText preview for .csv")
            return
        }
        #expect(!previewText.hasPrefix("\u{FEFF}"))
        #expect(previewText.hasPrefix("姓名,分数"))
    }

    @Test func defaultOutputDirectoryLivesUnderDocumentsAsky() {
        let dir = FileCreateTool.defaultOutputDirectory
        #expect(dir.lastPathComponent == "Asky")
        #expect(dir.deletingLastPathComponent().lastPathComponent == "Documents")
    }

    @Test func fileCreateToolRunsWithoutConfirmationForAgentAndBlocksMCP() async throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let outputDir = root.appendingPathComponent("DocumentsAsky", isDirectory: true)

        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [], approvalMode: .autoReview) },
            presenter: { _ in
                Issue.record("file_create should never trigger a confirmation prompt")
                return .rejected
            }
        )
        await service.register(FileCreateTool(outputDirectory: { outputDir }))

        // Exposed to in-app agent even when all optional sources are disabled
        let agentTools = await service.definitions(for: .agent(sessionID: "s1"))
        #expect(agentTools.contains { $0.name == FileCreateTool.toolName })

        // Never exposed to external MCP
        let mcpResult = await service.submit(ActionRequest(
            tool: FileCreateTool.toolName,
            arguments: ["fileName": "a.md", "content": "# hi"],
            origin: .mcp(instanceID: "ext"),
            intent: .explicitRequest
        ))
        #expect(mcpResult.status == .rejected)
        #expect(mcpResult.error?.code == .notExposed)

        // Executes directly for agent (even if intent is aiSuggested) and passes readback
        let result = await service.submit(ActionRequest(
            tool: FileCreateTool.toolName,
            arguments: [
                "fileName": "report.pdf",
                "content": "# 测试报告\n\n正文内容。",
                "summary": "一份测试 PDF"
            ],
            origin: .agent(sessionID: "s1"),
            intent: .aiSuggested
        ))
        #expect(result.status == .completed)
        let cards = GeneratedFileCard.from(tool: FileCreateTool.toolName, result: result)
        #expect(cards.count == 1)
        let card = cards[0]
        #expect(card.fileName == "report.pdf")
        #expect(card.fileExtension == "pdf")
        #expect(card.pageCount == 1)
        #expect(card.summary == "一份测试 PDF")
        #expect(card.managed == false)
        #expect(FileManager.default.fileExists(atPath: card.path))
        #expect(URL(filePath: card.path).deletingLastPathComponent().standardizedFileURL == outputDir.standardizedFileURL)

        // Second file with same name gets a clean numeric suffix instead of overwriting
        let second = await service.submit(ActionRequest(
            tool: FileCreateTool.toolName,
            arguments: ["fileName": "report.pdf", "content": "# 第二份报告"],
            origin: .agent(sessionID: "s1"),
            intent: .explicitRequest
        ))
        #expect(second.status == .completed)
        let secondCard = try #require(GeneratedFileCard.from(tool: FileCreateTool.toolName, result: second).first)
        #expect(secondCard.fileName == "report 2.pdf")
        #expect(FileManager.default.fileExists(atPath: secondCard.path))

        guard case .pdf? = PreviewFile(url: URL(filePath: card.path)) else {
            Issue.record("Expected pdf preview for generated .pdf")
            return
        }
    }

    @Test func rejectsUnsafeFileNamesAndEmptyContent() async throws {
        let (_, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = FileCreateTool(outputDirectory: { root.appendingPathComponent("Out", isDirectory: true) })

        for badName in ["", "../escape.txt", "nested/file.md", "a\\b.txt", ".hidden", "foo:bar.txt", ".."] {
            await #expect(throws: ToolError.self) {
                _ = try await tool.execute(["fileName": .string(badName), "content": "hello"])
            }
        }
        await #expect(throws: ToolError.self) {
            _ = try await tool.execute(["fileName": "empty.txt", "content": "   \n  "])
        }
    }

    @Test func generatedUserDirectoryFileSurvivesConversationDeletion() async throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let outputDir = root.appendingPathComponent("DocumentsAsky", isDirectory: true)

        let service = ToolService(
            store: store,
            policy: { PolicySnapshot(enabledSources: [], approvalMode: .autoReview) },
            presenter: { _ in .rejected }
        )
        await service.register(FileCreateTool(outputDirectory: { outputDir }))

        let conversations = ConversationStore(store)
        let cid = try conversations.create(title: "Generate report")
        let result = await service.submit(ActionRequest(
            tool: FileCreateTool.toolName,
            arguments: ["fileName": "notes.md", "content": "# Hello"],
            origin: .agent(sessionID: cid),
            intent: .explicitRequest
        ))
        let card = try #require(GeneratedFileCard.from(tool: FileCreateTool.toolName, result: result).first)
        #expect(FileManager.default.fileExists(atPath: card.path))

        try conversations.append(
            conversationID: cid,
            role: "tool",
            text: "调用 file_create",
            attachments: [],
            id: result.requestID,
            presentation: MessagePresentation(
                toolName: FileCreateTool.toolName,
                toolStatus: .completed,
                generatedFiles: [card]
            )
        )

        let history = ConversationHistoryService(store: store)
        let cleanup = try await history.delete(cid)
        #expect(cleanup.deletedIDs.contains(cid))
        #expect(cleanup.pendingFiles == 0)
        // User-facing Documents/Asky files are owned by the user and must not be deleted by chat cleanup.
        #expect(FileManager.default.fileExists(atPath: card.path))
    }
}

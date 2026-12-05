import Testing
@testable import Contracts

@Suite("AgentMessageSplit")
struct AgentMessageSplitTests {
    @Test("Plain single message stays intact")
    func plainMessage() {
        #expect(AgentMessageSplit.split("明早六点五十的闹钟已经定好。") == ["明早六点五十的闹钟已经定好。"])
    }

    @Test("Splits on standalone marker lines")
    func splitOnMarker() {
        let input = """
        千岛湖那页改好了，现在是 22 张照片，三组并列。
        <asky-split/>
        霞浦那页还在做，做好了再拿给你看。
        """
        #expect(AgentMessageSplit.split(input) == [
            "千岛湖那页改好了，现在是 22 张照片，三组并列。",
            "霞浦那页还在做，做好了再拿给你看。"
        ])
    }

    @Test("Splits on inline markers outside code fences")
    func splitOnInlineMarker() {
        let input = "第一件事搞定了。<asky-split/>另一件事还在跑。"
        #expect(AgentMessageSplit.split(input) == [
            "第一件事搞定了。",
            "另一件事还在跑。"
        ])
    }

    @Test("Ignores marker inside fenced code blocks while separating the code block into its own bubble")
    func ignoresMarkerInCodeFence() {
        let codeBlock = """
        ```markdown
        第一条
        <asky-split/>
        第二条
        ```
        """
        let input = """
        示例用法：
        \(codeBlock)
        """
        #expect(AgentMessageSplit.split(input) == ["示例用法：", codeBlock])
    }

    @Test("Caps maximum number of bubbles")
    func capsBubbles() {
        let input = (1...6).map { "消息 \($0)" }.joined(separator: "\n<asky-split/>\n")
        let parts = AgentMessageSplit.split(input)
        #expect(parts.count == AgentMessageSplit.maxBubbles)
        #expect(parts.first == "消息 1")
        #expect(parts.last?.contains("消息 6") == true)
    }

    @Test("Strips markers from pre-tool narration")
    func stripsNarrationMarkers() {
        #expect(AgentMessageSplit.strippingMarkers("我来帮你查一下<asky-split/>") == "我来帮你查一下")
    }

    @Test("Keeps multi-paragraph analysis and structured digests in a single bubble without explicit markers")
    func keepsStructuredLongReplyIntact() {
        let digest = """
        ### 大厂 AI 设计工程

        1. AWS 给编码 Agent 加了沙箱与决策小模型，用来做低延迟路由。
        2. 国产巨头也在跟进 Code + Work 两条线。

        ### AI 公司动态

        3. GPT-6.2 进了日常对话页。
        4. Anthropic 企业零留存安全方案进入公测。
        """
        #expect(AgentMessageSplit.split(digest) == [digest])

        let multiParagraphAnalysis = (1...6).map { "第 \($0) 段连贯分析内容。" }.joined(separator: "\n\n")
        #expect(AgentMessageSplit.split(multiParagraphAnalysis) == [multiParagraphAnalysis])
    }

    @Test("Does not split replies containing asky-form even if markers appear")
    func keepsFormReplyIntact() {
        let input = """
        还需要补一下会议时间：
        <asky-split/>
        ```asky-form
        {"title":"会议安排"}
        {"id":"start","type":"time","label":"开始时间","required":true}
        ```
        """
        let parts = AgentMessageSplit.split(input)
        #expect(parts.count == 1)
        #expect(!parts[0].contains(AgentMessageSplit.marker))
        #expect(parts[0].contains("```asky-form"))
    }

    @Test("Keeps non-empty XML asky-form replies intact with their closing tag")
    func keepsXMLFormReplyIntact() {
        let input = """
        还需要补一下会议时间：
        <asky-split/>
        <asky-form>
        {"title":"会议安排"}
        {"id":"start","type":"time","label":"开始时间","required":true}
        </asky-form>
        """
        let parts = AgentMessageSplit.split(input)
        #expect(parts.count == 1)
        #expect(!parts[0].contains(AgentMessageSplit.marker))
        #expect(parts[0].contains("<asky-form>"))
        #expect(parts[0].hasSuffix("</asky-form>"))
        #expect(AgentMessageSplit.strippingEmptyFormTags(input).hasSuffix("</asky-form>"))
    }

    @Test("Never rewrites field lines inside an XML asky-form block")
    func keepsFieldLinesInsideXMLForm() {
        let input = """
        <asky-form>
        {"id":"note","type":"text","label":"备注 <asky-split/>"}
        </asky-form>
        """
        let parts = AgentMessageSplit.split(input)
        #expect(parts.count == 1)
        #expect(parts[0].contains("备注 <asky-split/>"))
        #expect(parts[0].hasSuffix("</asky-form>"))
    }

    @Test("Strips empty asky-form XML tags and empty form fences outside code blocks")
    func stripsEmptyFormTags() {
        let multilineXML = """
        另外有个容易混淆的用法。

        ![示例](https://example.com/demo.jpg)

        <asky-form>
        </asky-form>
        """
        #expect(AgentMessageSplit.split(multilineXML) == [
            """
            另外有个容易混淆的用法。

            ![示例](https://example.com/demo.jpg)
            """
        ])

        let inlineVariants = [
            "正文\n\n<asky-form></asky-form>",
            "正文\n<asky-form/>",
            "正文\n<asky-form />",
            "正文\n\n```asky-form\n\n```",
            "正文\n</asky-form>"
        ]
        for variant in inlineVariants {
            #expect(AgentMessageSplit.split(variant) == ["正文"])
        }

        let emptyFenceWithSplit = """
        第一条
        <asky-split/>
        第二条

        ```asky-form
        ```
        """
        #expect(AgentMessageSplit.split(emptyFenceWithSplit) == ["第一条", "第二条"])

        let xmlBlock = """
        ```xml
        <asky-form>
        </asky-form>
        ```
        """
        let insideCodeBlock = """
        示例：

        \(xmlBlock)
        """
        #expect(AgentMessageSplit.split(insideCodeBlock) == ["示例：", xmlBlock])
    }

    @Test("Extracts top-level code blocks and tables into standalone bubbles")
    func extractsCodeBlocksAndTables() {
        let code = """
        ```typescript
        const name = "Niall";
        ```
        """
        let table = """
        | 内容 | 位置 |
        | --- | --- |
        | 代码块 | 这个气泡 |
        | 表格 | 也是这个气泡 |
        """
        let input = """
        不一定。正文、代码块和表格可以放在同一个气泡里；我分开发消息，才会拆成多个气泡。
        这条就是示范：

        \(code)

        \(table)
        """
        #expect(AgentMessageSplit.split(input) == [
            "不一定。正文、代码块和表格可以放在同一个气泡里；我分开发消息，才会拆成多个气泡。\n这条就是示范：",
            code,
            table
        ])
    }

    @Test("Supports borderless pipe tables, alignment markers, and keeps indented code in lists intact")
    func tableVariantsAndIndentedCode() {
        let borderlessTable = """
        功能 | 状态
        :--- | ---:
        语法高亮 | 支持
        独立气泡 | 支持
        """
        let input = """
        当前进展如下：

        \(borderlessTable)

        后续再补细节。
        """
        #expect(AgentMessageSplit.split(input) == [
            "当前进展如下：",
            borderlessTable,
            "后续再补细节。"
        ])

        let indentedInList = """
        步骤如下：
        1. 安装依赖
           ```bash
           swift test
           ```
        2. 运行构建
        """
        #expect(AgentMessageSplit.split(indentedInList) == [indentedInList])
    }
}

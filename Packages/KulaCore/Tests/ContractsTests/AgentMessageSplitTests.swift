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

    @Test("Auto-splits long pure-prose multi-paragraph summaries into natural bubbles in friendly mode only")
    func autoSplitsLongConversationalProse() {
        let p1 = "大概是这么回事：作者先立了个判断，Orca 不是又一个 IDE，而是 ADE，智能体开发环境。以前是人敲键盘、AI 补全，现在是同时指挥多个 AI 并行干活，人变成定规矩、派任务、验收拍板的人。他自己电脑上现在就这么跑着：接了 44 个仓库，挂着 9 个常驻 Bot，总管跑 Claude，剩下 8 个业务 Bot 跑 Antigravity，后台还有 13 条自动化任务。"
        let p2 = "文章分 7 步讲怎么搭起来：装好先锁安全，默认的 Yolo 完全访问一定要关掉，改成请求批准，顺手关掉会后台烧额度的 Look around；把项目加进来先跑一句只读指令试水；多任务用 git worktree 物理隔离并行跑；然后建第一个 Bot，每个 Bot 就是本机一个文件夹，里面有 SOUL.md、MEMORY.md、AGENTS.md，岗位边界和红线写进去。重头戏是第 5 步，6 套他自己真跑出来的打法：1 个总管加 8 个业务 Bot，坏了必须转总管；派工排队加独立复核，实施和复核分窗口、尽量用不同模型，两天拦下好几个真 bug。"
        let p3 = "最后两步是多机扩展和避坑：第二台 Mac 一分钟复制 5 个 Bot，4090 配对常驻服务端让 Bot 合盖也在线；坑包括额度会被放大、定时任务要加 precheck 探针、Bot 绝不要自作主张替老板恢复他自己关掉的开关。结尾他说今天只做 3 件事就够了：装好锁安全门，建一个只读或只出草稿的 Bot 跑三天，跑顺了再扩容。"
        let input = [p1, p2, p3].joined(separator: "\n\n")

        #expect(AgentMessageSplit.split(input) == [p1, p2, p3])
        #expect(AgentMessageSplit.split(input, autoSplitLongProse: false) == [input])
    }

    @Test("Balances 4+ long prose paragraphs to at most 3 bubbles and merges short fragments or colon lead-ins")
    func balancesLongProseAndMergesShortFragments() {
        let p1 = "第一段先说背景和判断，这个方案之所以能跑起来，主要是把代码仓库和常驻任务全部收拢到了一个统一的工作流里，人不再逐行改代码，而是只盯边界和验收结果。"
        let p2 = "第二段展开核心搭建步骤，先把权限锁死，默认全放开的模式一定要关掉，然后用独立的 worktree 做物理隔离，避免多个任务在同一个分支上互相踩文件。"
        let p3 = "第三段讲协作和复核机制，主控负责派活和兜底，业务节点分工处理具体改动，关键结论一定要换一个模型单独复核，能提前拦住不少隐蔽问题。"
        let p4 = "第四段补充日常避坑建议，额度消耗会随着并行度一起放大，所有定时任务都应该先做轻量探针检查，避免空跑浪费资源，也别让自动化覆盖手动开关。"
        let fourParagraphs = [p1, p2, p3, p4].joined(separator: "\n\n")
        let balanced = AgentMessageSplit.split(fourParagraphs)
        #expect(balanced.count == 3)
        #expect(balanced.joined(separator: "\n\n") == fourParagraphs)

        let shortLeadIn = "我刚把全文看了一遍，核心其实就三块。"
        let withShortLeadIn = [shortLeadIn, p1, p2, p3].joined(separator: "\n\n")
        #expect(AgentMessageSplit.split(withShortLeadIn) == [
            shortLeadIn + "\n\n" + p1,
            p2,
            p3
        ])

        let colonLeadIn = "这篇长文的核心拆解如下，我按作者自己的推进顺序给你理一遍，先把最重要的一层说清楚："
        let withColonLeadIn = [colonLeadIn, p1, p2, p3].joined(separator: "\n\n")
        #expect(AgentMessageSplit.split(withColonLeadIn) == [
            colonLeadIn + "\n\n" + p1,
            p2,
            p3
        ])
    }

    @Test("Ignores citation URLs when measuring length and keeps structured or medium-length replies intact")
    func respectsCitationWeightAndStructuredGuards() {
        let longURL = "https://example.com/very/long/article/path/with/query?utm_source=test&ref=abcdefghijk1234567890"
        let shortWithLinks = """
        这件事目前已经官宣了，核心变动主要是接口计费方式调整，对老用户暂时还有一段过渡期，不用立刻迁移。[来源](\(longURL))

        具体生效时间预计在下个月中旬，官方后续还会补一份更详细的迁移指南，到时候再看也不迟。[来源](\(longURL))
        """
        #expect(AgentMessageSplit.split(shortWithLinks) == [shortWithLinks])

        let longWithLinksP1 = "关于这次版本更新，官方最核心的变化是把底层调度引擎重写了一遍，重点解决并发任务过多时的卡顿和内存膨胀问题，同时把插件隔离机制默认打开，老插件不用改代码就能跑。[来源](\(longURL))"
        let longWithLinksP2 = "实际社区反馈整体偏正面，多数人提到切换窗口和长对话回放明显更跟手了，不过也有一部分重度用户反映首次升级后索引重建会占用几分钟 CPU，等重建跑完就恢复正常。[来源](\(longURL))"
        let longWithLinksP3 = "如果你现在正赶项目，建议先等一两天看有没有小补丁再升；要是平时项目切得特别勤，可以直接更，升级前顺手备份一下本地配置目录就稳妥了。[来源](\(longURL))"
        let longWithLinks = [longWithLinksP1, longWithLinksP2, longWithLinksP3].joined(separator: "\n\n")
        #expect(AgentMessageSplit.split(longWithLinks) == [longWithLinksP1, longWithLinksP2, longWithLinksP3])

        let chineseEnumList = """
        一、先锁好权限边界，把默认的完全放开模式关掉，所有涉及外部写入和删除的动作全部切到审批确认，避免自动化跑偏把本地环境改坏。

        二、再把多个任务拆到独立目录里并行执行，实施和复核尽量分开窗口并换不同模型交叉验证，这样复杂改动出问题的概率会低很多。

        三、最后再补监控和额度预算，所有后台定时任务先加探针判断有没有新变化，没有变化就直接跳过，别在空闲时段白白消耗额度。
        """
        #expect(AgentMessageSplit.split(chineseEnumList) == [chineseEnumList])

        let boldHeadingProse = """
        **核心结论**

        \(longWithLinksP1)

        \(longWithLinksP2)
        """
        #expect(AgentMessageSplit.split(boldHeadingProse) == [boldHeadingProse])

        let explicitTwoBubbles = "\(longWithLinksP1)\n\n\(longWithLinksP2)\n<asky-split/>\n\(longWithLinksP3)"
        #expect(AgentMessageSplit.split(explicitTwoBubbles) == [
            "\(longWithLinksP1)\n\n\(longWithLinksP2)",
            longWithLinksP3
        ])
    }
}

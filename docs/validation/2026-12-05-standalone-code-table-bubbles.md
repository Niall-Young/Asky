# 2026-12-05 代码块与表格独立气泡、代码高亮与无框表格样式验证

## 变更范围

- [AgentMessageSplit.swift](../../Packages/KulaCore/Sources/Contracts/AgentMessageSplit.swift)：在显式 `<asky-split/>` 分条基础上，自动将顶层围栏代码块与顶层 GFM 管道表格拆分为独立气泡；保留 `asky-form` 表单整体不拆、保留列表内缩进代码块以及代码块内的 `<asky-split/>` 原文。
- [SyntaxHighlighter.swift](../../Packages/KulaCore/Sources/ToolService/SyntaxHighlighter.swift)：为 `SyntaxLanguage` 增加 Markdown 围栏语言标识解析 `init?(fenceLanguage:)` 与标准化显示名 `displayName`。
- [ChatMarkdownView.swift](../../App/Sources/ChatMarkdownView.swift) 与 [AgentView.swift](../../App/Sources/AgentView.swift)：
  - 独立代码块气泡复用正常气泡背景与内边距（不套双层边框或分隔线），顶部显示 `</>` + 语言名与右侧复制按钮，正文接入 `SyntaxHighlighter` 明暗双主题语法高亮，并按内容自适应宽度（超宽时平滑横向滚动）。
  - 表格改为无外框、无表头底色、无竖线的横向分隔线样式（表头下线较清晰、数据行间细线、末行无底线），短表格自适应紧凑宽度，宽表格保留横向滚动与边缘渐隐。
- [AgentMessageSplitTests.swift](../../Packages/KulaCore/Tests/ContractsTests/AgentMessageSplitTests.swift)、[SyntaxHighlighterTests.swift](../../Packages/KulaCore/Tests/ToolServiceTests/SyntaxHighlighterTests.swift) 与 [AgentReplyRegression.swift](../../App/Tests/AgentReplyRegression.swift)：补充单测与暗/亮双模式可视化回归截图。

## 实际运行的检查

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（全部 Swift Testing 与 XCTest 套件通过，含 `AgentMessageSplit` 11 项、`SyntaxHighlighterTests` 10 项）。
2. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build`：通过（`BUILD SUCCEEDED`）。
3. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-agent-reply-regression.py --code-table-bubbles-preview`：通过（验证 4 条独立气泡拆分与暗/亮模式渲染，生成 `build/code-table-bubbles-dark.png` 与 `build/code-table-bubbles-light.png` 并目视确认）。
